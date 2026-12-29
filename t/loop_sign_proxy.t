#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use v5.26;

use Cwd        ();
use File::Spec ();
use File::Temp qw(tempdir);
use Test::More;

BEGIN {
    use_ok('AAPP::Loop::SignProxy');
    use_ok('AAPP::Loop::Signing');
    use_ok('AAPP::Loop::Runner');
}

my $ROOT    = Cwd::realpath( File::Spec->catdir( File::Spec->rel2abs(__FILE__), '..', '..' ) );
my $LIBEXEC = File::Spec->catdir( $ROOT, 'libexec' );
my $CLIENT  = File::Spec->catfile( $LIBEXEC, 'sign-client' );

subtest 'default_max_signs scaling' => sub {
    is( AAPP::Loop::SignProxy::default_max_signs( 0, 1 ), 20, 'issues default to 20' );
    is( AAPP::Loop::SignProxy::default_max_signs( 2, 0 ), 20, 'small plans floor at 20' );
    is( AAPP::Loop::SignProxy::default_max_signs( 8, 0 ), 28, 'larger plans scale as open_tasks * 3 + 4' );
};

subtest 'SSH round-trip via Unix socket, size/count caps, and cleanup' => sub {
    my $tmp = tempdir( CLEANUP => 1 );
    my $key = File::Spec->catfile( $tmp, 'loop_ed25519' );
    system( 'ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-C', 'sign-proxy-test', '-f', $key ) == 0
        or die "ssh-keygen failed";
    chmod( 0600, $key ) or die;

    my $proxy = AAPP::Loop::SignProxy::start(
        format    => 'ssh',
        key       => $key,
        sign_env  => { SSH_AUTH_SOCK => undef },
        libexec   => $LIBEXEC,
        max_signs => 2,
    );
    my $sock = $proxy->socket_path();
    ok( -S $sock, 'socket created' );
    my $env = AAPP::Loop::Signing::proxy_env( format => 'ssh', socket_path => $sock, libexec => $LIBEXEC );

    # Sign buffer 1 via libexec/sign-client (no private key path in env)
    my $buf1 = File::Spec->catfile( $tmp, 'commit1.txt' );
    open( my $fh, '>:raw', $buf1 ) or die;
    print {$fh} "tree 0000\n\nhello\n";
    close($fh);

    my $r1 = AAPP::Loop::Runner::run(
        cmd => [ $CLIENT, '-Y', 'sign', '-n', 'git', '-f', 'aapp-loop-sign-proxy', $buf1 ],
        env => $env,
    );
    is( $r1->{exit_code}, 0, 'first SSH sign succeeds via proxy' ) or diag( $r1->{stderr} );
    ok( -f "$buf1.sig", 'signature file written next to buffer' );
    open( my $sfh, '<:raw', "$buf1.sig" ) or die;
    my $sig = do { local $/; <$sfh> };
    close($sfh);
    like( $sig, qr/-----BEGIN SSH SIGNATURE-----/, 'signature is armored SSH signature' );

    # Payload exceeding 64 KiB rejected
    my $big = File::Spec->catfile( $tmp, 'big.txt' );
    open( $fh, '>:raw', $big ) or die;
    print {$fh} ( 'x' x 70000 );
    close($fh);
    my $rbig = AAPP::Loop::Runner::run(
        cmd => [ $CLIENT, '-Y', 'sign', '-n', 'git', '-f', 'aapp-loop-sign-proxy', $big ],
        env => $env,
    );
    isnt( $rbig->{exit_code}, 0, 'oversized payload rejected' );
    like( $rbig->{stderr}, qr/64 KiB/, 'error mentions 64 KiB limit' );

    # Second valid sign hits cap (2/2), third is rejected
    my $r2 = AAPP::Loop::Runner::run(
        cmd => [ $CLIENT, '-Y', 'sign', '-n', 'git', '-f', 'aapp-loop-sign-proxy', $buf1 ],
        env => $env,
    );
    is( $r2->{exit_code}, 0, 'second SSH sign succeeds at cap' );

    my $r3 = AAPP::Loop::Runner::run(
        cmd => [ $CLIENT, '-Y', 'sign', '-n', 'git', '-f', 'aapp-loop-sign-proxy', $buf1 ],
        env => $env,
    );
    isnt( $r3->{exit_code}, 0, 'third SSH sign rejected past max_signs_per_turn' );
    like( $r3->{stderr}, qr/max_signs_per_turn/, 'error mentions max_signs_per_turn' );

    # Stop cleans up socket and temp directory
    $proxy->stop();
    ok( !-e $sock, 'socket unlinked after stop' );
    ok( !-d $proxy->{sock_dir}, 'socket directory removed after stop' );
};

subtest 'OpenPGP round-trip via Unix socket (--status-fd and SIG_CREATED)' => sub {
    my $tmp     = tempdir( CLEANUP => 1 );
    my $fakelib = File::Spec->catdir( $tmp, 'libexec' );
    mkdir($fakelib) or die;
    my $fake_gpg = File::Spec->catfile( $fakelib, 'gpg-sign' );
    open( my $gfh, '>', $fake_gpg ) or die;
    print {$gfh} <<'PERL';
#!/usr/bin/env perl
use strict;
use warnings;
binmode(STDIN);
my $in = do { local $/; <STDIN> };
print "-----BEGIN PGP SIGNATURE-----\nFAKE-SIG-" . length($in) . "\n-----END PGP SIGNATURE-----\n";
exit 0;
PERL
    close($gfh);
    chmod( 0755, $fake_gpg ) or die;

    my $proxy = AAPP::Loop::SignProxy::start(
        format    => 'openpgp',
        key       => 'FAKEKEYID',
        sign_env  => {},
        libexec   => $fakelib,
        max_signs => 5,
    );
    my $env = AAPP::Loop::Signing::proxy_env( format => 'openpgp', socket_path => $proxy->socket_path(), libexec => $LIBEXEC );
    is( $env->{GIT_CONFIG_KEY_2}, 'gpg.program', 'proxy_env sets gpg.program for openpgp' );

    my $st_file = File::Spec->catfile( $tmp, 'status.txt' );
    my $cmd = sprintf(
        'exec 3>%s; exec %s --status-fd=3 -bsau aapp-loop-sign-proxy',
        $st_file, $CLIENT,
    );
    my $res = AAPP::Loop::Runner::run(
        cmd   => [ 'sh', '-c', $cmd ],
        env   => $env,
        stdin => "tree 0000\n\nopenpgp test\n",
    );
    is( $res->{exit_code}, 0, 'OpenPGP sign succeeds via proxy' ) or diag( $res->{stderr} );
    like( $res->{stdout}, qr/-----BEGIN PGP SIGNATURE-----/, 'armored PGP signature printed to stdout' );
    ok( -f $st_file, 'status-fd file created' );
    open( my $sfh, '<:raw', $st_file ) or die;
    my $st_out = do { local $/; <$sfh> };
    close($sfh);
    like( $st_out, qr/\[GNUPG:\] SIG_CREATED/, 'SIG_CREATED emitted on status-fd' );

    $proxy->stop();
    ok( !-e $proxy->socket_path(), 'openpgp socket unlinked after stop' );
};

done_testing();
