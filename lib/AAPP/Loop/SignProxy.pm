package AAPP::Loop::SignProxy;

use strict;
use warnings;
use utf8;
use v5.26;

use File::Path       ();
use File::Spec       ();
use File::Temp       ();
use IO::Socket::UNIX ();
use POSIX            ();
use Time::HiRes      ();

use constant MAX_PAYLOAD_BYTES => 65536;

# Usage     : my $cap = AAPP::Loop::SignProxy::default_max_signs($open_tasks, $is_issue)
# Purpose   : Computes the default per-turn signing request cap: 20 for issues, else
#             max(20, open_tasks * 3 + 4) for plans.
# Returns   : Positive integer cap.
sub default_max_signs
{
    my ( $open_tasks, $is_issue ) = @_;
    return 20 if $is_issue;
    my $n = ( defined $open_tasks && $open_tasks > 0 ? $open_tasks : 0 ) * 3 + 4;
    return $n < 20 ? 20 : $n;
}

# Usage     : my $proxy = AAPP::Loop::SignProxy::start(format => 'ssh'|'openpgp', sign_env => \%env, ...)
# Purpose   : Creates a short-lived 0750 directory and 0660 Unix domain socket, then forks a
#             listener child holding the loop's signing environment so agent turns can request
#             signatures without ever seeing private keys or passphrases.
# Returns   : Blessed AAPP::Loop::SignProxy object (call stop() to reap and unlink).
sub start
{
    my (%opt)     = @_;
    my $format    = $opt{format}    or die "AAPP::Loop::SignProxy::start: format required";
    my $sign_env  = $opt{sign_env}  // {};
    my $libexec   = $opt{libexec}   // '';
    my $max_signs = $opt{max_signs} // 20;
    my $group     = $opt{group};
    my $key       = $opt{key} // _extract_git_config( $sign_env, 'user.signingkey' );

    die "AAPP::Loop::SignProxy::start: unsupported format '$format'\n"
        unless $format eq 'ssh' || $format eq 'openpgp';
    die "AAPP::Loop::SignProxy::start: signing key required\n"
        unless defined $key && $key ne '';

    my $sock_dir = File::Temp::tempdir( 'aapp-sign-XXXXXX', TMPDIR => 1, CLEANUP => 0 );
    chmod( 0750, $sock_dir ) or die "chmod 0750 '$sock_dir': $!";
    my $gid;
    if ( defined $group && $group ne '' ) {
        $gid = getgrnam($group);
        if ( !defined $gid ) {
            File::Path::remove_tree($sock_dir);
            die "AAPP::Loop::SignProxy::start: group '$group' does not exist\n";
        }
        if ( chown( -1, $gid, $sock_dir ) != 1 ) {
            my $err = $!;
            File::Path::remove_tree($sock_dir);
            die "AAPP::Loop::SignProxy::start: chown group '$group' on '$sock_dir' failed: $err\n";
        }
    }
    my $sock_path = File::Spec->catfile( $sock_dir, 'sign.sock' );

    # Create the listening socket before forking so it exists immediately when start() returns.
    my $server = IO::Socket::UNIX->new(
        Type   => IO::Socket::UNIX::SOCK_STREAM(),
        Local  => $sock_path,
        Listen => 8,
    ) or do {
        File::Path::remove_tree($sock_dir);
        die "AAPP::Loop::SignProxy::start: cannot bind '$sock_path': $!";
    };
    chmod( 0660, $sock_path ) or do {
        close($server);
        File::Path::remove_tree($sock_dir);
        die "chmod 0660 '$sock_path': $!";
    };
    if ( defined $gid ) {
        if ( chown( -1, $gid, $sock_path ) != 1 ) {
            my $err = $!;
            close($server);
            File::Path::remove_tree($sock_dir);
            die "AAPP::Loop::SignProxy::start: chown group '$group' on '$sock_path' failed: $err\n";
        }
    }

    my $pid = fork();
    if ( !defined $pid ) {
        close($server);
        File::Path::remove_tree($sock_dir);
        die "AAPP::Loop::SignProxy::start: fork failed: $!";
    }

    if ( $pid == 0 ) {
        my $stop = 0;
        local $SIG{TERM} = sub { $stop = 1 };
        local $SIG{INT}  = sub { $stop = 1 };
        local $SIG{PIPE} = 'IGNORE';

        my $count = 0;
        while ( !$stop ) {
            my $client = $server->accept();
            last if !$client;
            last if $stop;
            _handle_client( $client, $format, $key, $sign_env, $libexec, \$count, $max_signs );
            close($client);
        }
        close($server);
        POSIX::_exit(0);
    }

    close($server);
    return bless {
        pid       => $pid,
        sock_dir  => $sock_dir,
        sock_path => $sock_path,
        format    => $format,
        max_signs => $max_signs,
        stopped   => 0,
    }, 'AAPP::Loop::SignProxy';
}

# Usage     : my $path = $proxy->socket_path()
# Purpose   : Returns the Unix domain socket path for AAPP_LOOP_SIGN_SOCK.
# Returns   : Absolute socket path string.
sub socket_path
{
    return $_[0]->{sock_path};
}

# Usage     : $proxy->stop(grace => $secs)
# Purpose   : Terminates and reaps the listener child (TERM then KILL after grace)
#             and unlinks the socket and temp directory.
# Returns   : 1.
sub stop
{
    my ( $self, %opt ) = @_;
    return 1 if $self->{stopped};
    $self->{stopped} = 1;
    my $grace = defined $opt{grace} ? $opt{grace} : 5;

    if ( defined $self->{pid} && $self->{pid} > 0 ) {
        kill( 'TERM', $self->{pid} );
        my $deadline = Time::HiRes::time() + $grace;
        my $reaped   = 0;
        while ( Time::HiRes::time() < $deadline ) {
            my $w = waitpid( $self->{pid}, POSIX::WNOHANG() );
            if ( $w == $self->{pid} || $w == -1 ) {
                $reaped = 1;
                last;
            }
            Time::HiRes::sleep(0.05);
        }
        if ( !$reaped ) {
            kill( 'KILL', $self->{pid} );
            waitpid( $self->{pid}, 0 );
        }
    }
    unlink( $self->{sock_path} ) if defined $self->{sock_path} && -e $self->{sock_path};
    File::Path::remove_tree( $self->{sock_dir} ) if defined $self->{sock_dir} && -d $self->{sock_dir};
    return 1;
}

sub DESTROY
{
    my ($self) = @_;
    $self->stop() if !$self->{stopped};
}

sub _handle_client
{
    my ( $client, $expected_fmt, $key, $sign_env, $libexec, $count_ref, $max_signs ) = @_;
    binmode($client);

    my $fmt = _read_frame( $client, 16 );
    if ( !defined $fmt ) {
        _write_response( $client, 'ER', 'invalid format frame' );
        return;
    }
    if ( $fmt ne $expected_fmt ) {
        _write_response( $client, 'ER', "format '$fmt' not allowed (expected '$expected_fmt')" );
        return;
    }

    my $payload = _read_frame( $client, MAX_PAYLOAD_BYTES() );
    if ( !defined $payload ) {
        _write_response( $client, 'ER', 'payload missing or exceeds 64 KiB limit' );
        return;
    }

    if ( $$count_ref >= $max_signs ) {
        _write_response( $client, 'ER', "max_signs_per_turn ($max_signs) reached" );
        return;
    }
    $$count_ref++;

    my ( $ok, $sig, $err ) = _sign_payload( $expected_fmt, $key, $payload, $sign_env, $libexec );
    if ($ok) {
        _write_response( $client, 'OK', $sig );
    }
    else {
        _write_response( $client, 'ER', $err || 'signing failed' );
    }
}

sub _sign_payload
{
    my ( $format, $key, $payload, $sign_env, $libexec ) = @_;
    require AAPP::Loop::Runner;

    if ( $format eq 'ssh' ) {
        my ( $fh, $tmp ) = File::Temp::tempfile( 'aapp-sign-buf-XXXXXX', TMPDIR => 1, UNLINK => 0 );
        binmode($fh);
        print {$fh} $payload;
        close($fh);
        my $sig_file = "$tmp.sig";

        my $res = AAPP::Loop::Runner::run(
            cmd => [ 'ssh-keygen', '-Y', 'sign', '-n', 'git', '-f', $key, $tmp ],
            env => $sign_env,
        );
        if ( $res->{exit_code} != 0 || !-f $sig_file ) {
            unlink( $tmp, $sig_file );
            my $msg = $res->{stderr} || $res->{stdout} || "ssh-keygen exited $res->{exit_code}";
            $msg =~ s/\s+\z//;
            return ( 0, undef, $msg );
        }
        open( my $sfh, '<:raw', $sig_file ) or do {
            unlink( $tmp, $sig_file );
            return ( 0, undef, "cannot read signature file: $!" );
        };
        my $sig = do { local $/; <$sfh> };
        close($sfh);
        unlink( $tmp, $sig_file );
        return ( 1, $sig, undef );
    }

    my $gpg_sign = File::Spec->catfile( $libexec, 'gpg-sign' );
    my $res = AAPP::Loop::Runner::run(
        cmd   => [ $gpg_sign, '-bsau', $key ],
        env   => $sign_env,
        stdin => $payload,
    );
    if ( $res->{exit_code} != 0 ) {
        my $msg = $res->{stderr} || $res->{stdout} || "gpg-sign exited $res->{exit_code}";
        $msg =~ s/\s+\z//;
        return ( 0, undef, $msg );
    }
    return ( 1, $res->{stdout}, undef );
}

sub _read_frame
{
    my ( $fh, $max_len ) = @_;
    my $len_bytes = _read_exact( $fh, 4 );
    return if !defined $len_bytes;
    my $len = unpack( 'N', $len_bytes );
    return if $len > $max_len;
    return '' if $len == 0;
    return _read_exact( $fh, $len );
}

sub _read_exact
{
    my ( $fh, $want ) = @_;
    my $buf = '';
    while ( length($buf) < $want ) {
        my $chunk = '';
        my $n = sysread( $fh, $chunk, $want - length($buf) );
        return if !defined $n || $n == 0;
        $buf .= $chunk;
    }
    return $buf;
}

sub _write_response
{
    my ( $fh, $status, $body ) = @_;
    $body //= '';
    my $frame = $status . pack( 'N', length($body) ) . $body;
    my $off = 0;
    while ( $off < length($frame) ) {
        local $SIG{PIPE} = 'IGNORE';
        my $n = syswrite( $fh, $frame, length($frame) - $off, $off );
        last if !defined $n || $n <= 0;
        $off += $n;
    }
}

sub _extract_git_config
{
    my ( $env, $want ) = @_;
    my $count = $env->{GIT_CONFIG_COUNT} // 0;
    for my $i ( 0 .. $count - 1 ) {
        my $k = $env->{"GIT_CONFIG_KEY_$i"} // '';
        return $env->{"GIT_CONFIG_VALUE_$i"} if lc($k) eq lc($want);
    }
    return;
}

1;
