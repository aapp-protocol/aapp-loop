package AAPP::Loop::Runner;

use strict;
use warnings;
use utf8;
use v5.26;

use Encode      qw(FB_DEFAULT);
use Errno       qw(EAGAIN EWOULDBLOCK EPERM EPIPE);
use Fcntl       ();
use IO::Select  ();
use POSIX       ();
use Time::HiRes ();

# Usage     : my $wrapped = AAPP::Loop::Runner::build_isolated_cmd(\@cmd, \%env, $agent_user)
# Purpose   : Wraps a command in `sudo -n -H -u <agent_user> -- /usr/bin/env KEY=VAL ... <cmd>`
#             passing only explicitly allowlisted non-secret environment variables (no shell, no -E).
# Returns   : Arrayref command list.
sub build_isolated_cmd
{
    my ( $cmd, $env, $agent_user ) = @_;
    return [ @$cmd ] if !defined $agent_user || $agent_user eq '';

    my @kv;
    if ( ref $env eq 'HASH' ) {
        for my $k ( sort keys %$env ) {
            next unless defined $env->{$k};
            next unless $k =~ /\A(?:GIT_CONFIG_COUNT|GIT_CONFIG_KEY_\d+|GIT_CONFIG_VALUE_\d+|AAPP_LOOP_SIGN_SOCK|AAPP_LIB|AAPP_AGENT_[A-Z0-9_]+|REPO_ROOT|AAPP_REPO_ROOT|PATH|LANG|LC_[A-Z0-9_]+|TERM|HOME|XDG_[A-Z0-9_]+)\z/;
            push @kv, "$k=$env->{$k}";
        }
    }
    return [ 'sudo', '-n', '-H', '-u', $agent_user, '--', '/usr/bin/env', @kv, @$cmd ];
}

# Usage     : my $handle = AAPP::Loop::Runner::start(cmd => \@cmd, cwd => $dir, env => \%env, stdin => $text, agent_user => $user)
# Purpose   : Forks and execs a command directly (no shell) in its own session/process group with
#             piped stdout/stderr and non-blocking stdin streamed during wait() to avoid deadlocks.
#             When agent_user is set, invokes via sudo -n -H -u with allowlisted env.
# Returns   : Handle hashref containing pid, pipe fds, stdin buffer, and state flags.
sub start
{
    my (%opt)      = @_;
    my $cmd        = $opt{cmd} or die "AAPP::Loop::Runner::start: cmd required";
    my $cwd        = $opt{cwd};
    my $env        = $opt{env};
    my $stdin      = $opt{stdin};
    my $agent_user = $opt{agent_user};
    my $exec_cmd   = build_isolated_cmd( $cmd, $env, $agent_user );

    pipe( my $out_r, my $out_w ) or die "pipe stdout: $!";
    pipe( my $err_r, my $err_w ) or die "pipe stderr: $!";
    my ( $in_r, $in_w );
    if ( defined $stdin ) {
        pipe( $in_r, $in_w ) or die "pipe stdin: $!";
    }

    my $pid = fork();
    die "fork: $!" unless defined $pid;

    # Create a new session and process group so TERM/KILL reaches every descendant
    # command spawned by the vendor CLI (and not just the top-level PID).
    if ( $pid == 0 ) {
        eval { POSIX::setsid(); };
        POSIX::setpgid( 0, 0 );
        close($out_r);
        close($err_r);
        open( STDOUT, '>&', $out_w ) or POSIX::_exit(127);
        open( STDERR, '>&', $err_w ) or POSIX::_exit(127);
        close($out_w);
        close($err_w);

        if ( defined $stdin ) {
            close($in_w);
            open( STDIN, '<&', $in_r ) or POSIX::_exit(127);
            close($in_r);
        }
        else {
            open( STDIN, '<', '/dev/null' ) or POSIX::_exit(127);
        }

        if ( defined $cwd && $cwd ne '' ) {
            chdir($cwd) or POSIX::_exit(127);
        }
        if ( $env && !( defined $agent_user && $agent_user ne '' ) ) {
            for my $k ( keys %$env ) {
                if ( defined $env->{$k} ) {
                    $ENV{$k} = $env->{$k};
                }
                else {
                    delete $ENV{$k};
                }
            }
        }
        exec { $exec_cmd->[0] } @$exec_cmd or POSIX::_exit(127);
    }

    # Parent: best-effort setpgid in case child hasn't run it yet.
    eval { POSIX::setpgid( $pid, $pid ); };
    close($out_w);
    close($err_w);

    # Encode stdin to raw UTF-8 bytes up front and mark the write end non-blocking.
    # wait() feeds stdin alongside reading stdout/stderr so large prompts never deadlock
    # against a CLI that produces output before draining stdin.
    my $in_bytes = '';
    if ( defined $stdin ) {
        close($in_r);
        $in_bytes = utf8::is_utf8($stdin) ? Encode::encode_utf8($stdin) : $stdin;
        if ( length($in_bytes) == 0 ) {
            close($in_w);
            $in_w = undef;
        }
        else {
            _set_nonblock($in_w);
        }
    }

    return {
        pid          => $pid,
        agent_user   => $agent_user,
        in_fh        => $in_w,
        in_buf       => $in_bytes,
        in_off       => 0,
        out_fh       => $out_r,
        err_fh       => $err_r,
        out_raw      => '',
        err_raw      => '',
        out_line_raw => '',
        stdout       => '',
        stderr       => '',
        out_buf      => '',
        err_buf      => '',
        done         => 0,
        stopped      => 0,
        signaled     => 0,
        killed       => 0,
        exit_code    => undef,
        raw_status   => undef,
    };
}

# Usage     : my $res = AAPP::Loop::Runner::wait($handle, on_line => \&cb, on_tick => \&cb)
# Purpose   : Multiplexes non-blocking stdin writes with stdout/stderr reads until exit or stop(),
#             invoking on_line per stdout line and on_tick periodically while waiting.
# Returns   : Result hashref { exit_code, raw_status, stdout, stderr, signaled, killed }.
sub wait
{
    my ( $h, %opt ) = @_;
    return _result($h) if $h->{done};

    my $on_line   = $opt{on_line};
    my $on_tick   = $opt{on_tick};
    my $rsel      = IO::Select->new( grep { defined $_ } ( $h->{out_fh}, $h->{err_fh} ) );
    my $wsel      = IO::Select->new( defined $h->{in_fh} ? ( $h->{in_fh} ) : () );
    my $last_tick = Time::HiRes::time();

    # Multiplex stdin writes with stdout/stderr reads in a single select loop.
    # Polling with a 0.2s timeout ensures $h->{stopped} (set from a signal handler)
    # and periodic on_tick callbacks fire promptly even when pipes are quiet.
    while ( !$h->{stopped} && ( $rsel->count() > 0 || $wsel->count() > 0 ) ) {
        my ( $rready, $wready ) = IO::Select->select(
            $rsel->count() ? $rsel : undef,
            $wsel->count() ? $wsel : undef,
            undef,
            0.2,
        );
        last if $h->{stopped};

        for my $fh ( @{ $wready // [] } ) {
            my $rem = length( $h->{in_buf} ) - $h->{in_off};
            if ( $rem <= 0 ) {
                $wsel->remove($fh);
                close($fh);
                $h->{in_fh} = undef;
                next;
            }
            my $chunk = $rem > 65536 ? 65536 : $rem;
            local $SIG{PIPE} = 'IGNORE';
            my $n = syswrite( $fh, $h->{in_buf}, $chunk, $h->{in_off} );
            if ( defined $n ) {
                $h->{in_off} += $n;
                if ( $h->{in_off} >= length( $h->{in_buf} ) ) {
                    $wsel->remove($fh);
                    close($fh);
                    $h->{in_fh} = undef;
                }
            }
            elsif ( $! == EAGAIN || $! == EWOULDBLOCK ) {
                next;
            }
            else {
                $wsel->remove($fh);
                close($fh);
                $h->{in_fh} = undef;
            }
        }

        for my $fh ( @{ $rready // [] } ) {
            my $buf = '';
            my $n   = sysread( $fh, $buf, 8192 );
            if ( !$n ) {
                $rsel->remove($fh);
                close($fh);
                $h->{out_fh} = undef if defined $h->{out_fh} && $fh == $h->{out_fh};
                $h->{err_fh} = undef if defined $h->{err_fh} && $fh == $h->{err_fh};
                next;
            }
            # Buffer raw bytes instead of decoding each 8 KB chunk independently, so a
            # multi-byte UTF-8 character split across reads is never corrupted.
            if ( defined $h->{out_fh} && $fh == $h->{out_fh} ) {
                $h->{out_raw} .= $buf;
                if ($on_line) {
                    $h->{out_line_raw} .= $buf;
                    while ( $h->{out_line_raw} =~ s/^(.*?)\r?\n// ) {
                        my $line = Encode::decode( 'UTF-8', $1, Encode::FB_DEFAULT() );
                        $on_line->($line);
                    }
                }
            }
            else {
                $h->{err_raw} .= $buf;
            }
        }

        if ($on_tick) {
            my $now = Time::HiRes::time();
            if ( $now - $last_tick >= 0.5 ) {
                $on_tick->();
                $last_tick = $now;
            }
        }
    }

    # Decode the complete stdout/stderr streams once EOF or stop is reached.
    $h->{stdout} = Encode::decode( 'UTF-8', $h->{out_raw} // '', Encode::FB_DEFAULT() );
    $h->{stderr} = Encode::decode( 'UTF-8', $h->{err_raw} // '', Encode::FB_DEFAULT() );

    if ( $on_line && length( $h->{out_line_raw} // '' ) ) {
        my $tail = Encode::decode( 'UTF-8', $h->{out_line_raw}, Encode::FB_DEFAULT() );
        $on_line->($tail);
        $h->{out_line_raw} = '';
    }

    if ( !$h->{done} ) {
        waitpid( $h->{pid}, 0 );
        my $status = $?;
        $h->{raw_status} = $status;
        $h->{exit_code}  = $status >> 8;
        $h->{signaled} ||= ( $status & 127 ) ? 1 : 0;
        $h->{done} = 1;
    }

    close( $h->{in_fh} )  if defined $h->{in_fh};
    close( $h->{out_fh} ) if defined $h->{out_fh};
    close( $h->{err_fh} ) if defined $h->{err_fh};
    $h->{in_fh} = $h->{out_fh} = $h->{err_fh} = undef;

    return _result($h);
}

# Usage     : my $res = AAPP::Loop::Runner::stop($handle, grace => 5)
# Purpose   : Signals the process group with TERM, waits up to grace seconds, then sends KILL.
#             Sets stopped flag without closing fds so a concurrent wait() returns cleanly.
# Returns   : Result hashref { exit_code, raw_status, stdout, stderr, signaled, killed }.
sub stop
{
    my ( $h, %opt ) = @_;
    return _result($h) if $h->{done};

    my $grace      = defined $opt{grace} ? $opt{grace} : 5;
    my $pid        = $h->{pid};
    my $agent_user = $h->{agent_user};
    my $sudo_kill  = $opt{sudo_kill} // sub {
        my ( $sig, $target_pid ) = @_;
        system( 'sudo', '-n', '-u', $agent_user, '--', '/bin/kill', "-$sig", '--', "$target_pid" );
    };

    $h->{stopped}  = 1;
    $h->{signaled} = 1;

    # Send TERM first so CLIs can tear down their own subprocesses cleanly, then
    # escalate to KILL on the whole group if the process ignores TERM past $grace.
    # Capture $! right after each kill() so EPERM is never clobbered.
    my $t1 = kill( 'TERM', $pid );
    my $e1 = $t1 ? 0 : ( $! + 0 );
    my $t2 = kill( 'TERM', -$pid );
    my $e2 = $t2 ? 0 : ( $! + 0 );
    if ( defined $agent_user && $agent_user ne '' && ( $e1 == EPERM || $e2 == EPERM ) ) {
        $sudo_kill->( 'TERM', -$pid );
    }

    my $deadline = Time::HiRes::time() + $grace;
    my $reaped   = 0;
    while ( Time::HiRes::time() < $deadline ) {
        my $w = waitpid( $pid, POSIX::WNOHANG() );
        if ( $w == $pid || $w == -1 ) {
            $reaped = 1;
            last;
        }
        Time::HiRes::sleep(0.05);
    }

    if ( !$reaped ) {
        my $k1 = kill( 'KILL', -$pid );
        my $ke1 = $k1 ? 0 : ( $! + 0 );
        my $k2 = kill( 'KILL', $pid );
        my $ke2 = $k2 ? 0 : ( $! + 0 );
        if ( defined $agent_user && $agent_user ne '' && ( $ke1 == EPERM || $ke2 == EPERM ) ) {
            $sudo_kill->( 'KILL', -$pid );
        }
        $h->{killed} = 1;
        waitpid( $pid, 0 );
    }
    else {
        my $k  = kill( 'KILL', -$pid );
        my $ke = $k ? 0 : ( $! + 0 );
        if ( defined $agent_user && $agent_user ne '' && $ke == EPERM ) {
            $sudo_kill->( 'KILL', -$pid );
        }
    }

    my $status = $?;
    $h->{raw_status} = $status;
    $h->{exit_code}  = $status >> 8;
    $h->{done}       = 1;
    return _result($h);
}

# Usage     : my $res = AAPP::Loop::Runner::run(cmd => \@cmd, cwd => $dir, env => \%env, ...)
# Purpose   : Convenience wrapper: starts a process and waits for it to finish.
# Returns   : Result hashref { exit_code, raw_status, stdout, stderr, signaled, killed }.
sub run
{
    my (%opt) = @_;
    my $h = start(%opt);
    return AAPP::Loop::Runner::wait(
        $h,
        on_line => $opt{on_line},
        on_tick => $opt{on_tick},
    );
}

sub _set_nonblock
{
    my ($fh) = @_;
    my $flags = fcntl( $fh, Fcntl::F_GETFL(), 0 );
    return unless defined $flags;
    fcntl( $fh, Fcntl::F_SETFL(), $flags | Fcntl::O_NONBLOCK() );
}

sub _result
{
    my ($h) = @_;
    return {
        exit_code  => $h->{exit_code},
        raw_status => $h->{raw_status},
        stdout     => $h->{stdout},
        stderr     => $h->{stderr},
        signaled   => $h->{signaled},
        killed     => $h->{killed},
    };
}

1;
