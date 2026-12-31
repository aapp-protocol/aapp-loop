#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use v5.26;

use File::Temp qw(tempdir);
use Test::More;

BEGIN {
    use_ok('AAPP::Loop::Runner');
}

subtest 'Live output, exit codes, working folder and quoting' => sub {
    my $tmp = tempdir( CLEANUP => 1 );
    my @lines;
    my $res = AAPP::Loop::Runner::run(
        cmd     => [ $^X, '-e', 'print "a=$ARGV[0]\n"; print "b=$ARGV[1]\n";', 'hello world', "it's \"quoted\"" ],
        cwd     => $tmp,
        on_line => sub { push @lines, $_[0] },
    );
    is( $res->{exit_code}, 0, 'exit code 0' );
    ok( !$res->{signaled}, 'not signaled' );
    is_deeply( \@lines, [ 'a=hello world', "b=it's \"quoted\"" ], 'arguments with spaces/quotes passed without shell' );

    my $pwd_res = AAPP::Loop::Runner::run(
        cmd => [ $^X, '-MCwd', '-e', 'print Cwd::getcwd(), "\n"' ],
        cwd => $tmp,
    );
    is( $pwd_res->{exit_code}, 0, 'cwd test exit 0' );
    chomp( my $got_cwd = $pwd_res->{stdout} );
    is( $got_cwd, $tmp, 'runs in requested working folder' );

    my $rc_res = AAPP::Loop::Runner::run(
        cmd => [ $^X, '-e', 'exit 42' ],
        cwd => $tmp,
    );
    is( $rc_res->{exit_code}, 42, 'non-zero exit code preserved' );
};

subtest 'Stop cleans up process group and KILLs child ignoring TERM' => sub {
    my $tmp     = tempdir( CLEANUP => 1 );
    my $pidfile = "$tmp/grandchild.pid";

    my $script = <<'PERL';
my $pidfile = shift @ARGV;
$SIG{TERM} = 'IGNORE';
my $pid = fork();
die "fork: $!" unless defined $pid;
if ($pid == 0) {
    $SIG{TERM} = 'IGNORE';
    sleep 60;
    exit 0;
}
open(my $fh, '>', $pidfile) or die $!;
print {$fh} "$pid\n";
close($fh);
select(undef, undef, undef, 60);
PERL

    my $handle = AAPP::Loop::Runner::start(
        cmd => [ $^X, '-e', $script, $pidfile ],
        cwd => $tmp,
    );
    ok( $handle && $handle->{pid}, 'started child process' );

    my $gc_pid;
    for ( 1 .. 50 ) {
        if ( -s $pidfile ) {
            open( my $fh, '<', $pidfile ) or die $!;
            chomp( $gc_pid = <$fh> );
            close($fh);
            last;
        }
        select( undef, undef, undef, 0.05 );
    }
    ok( $gc_pid, 'grandchild pid recorded' );

    my $res = AAPP::Loop::Runner::stop( $handle, grace => 0.3 );
    ok( $res->{signaled} || $res->{killed}, 'stop terminated ignoring process' );

    # Give kernel a moment to reap
    select( undef, undef, undef, 0.1 );
    ok( !kill( 0, $handle->{pid} ), 'child process is gone' );
    ok( !kill( 0, $gc_pid ),         'grandchild process in group is gone' );
};

subtest 'Large stdin and stdout do not deadlock (F12)' => sub {
    my $big = ( "x" x 99 ) . "\n";
    $big = $big x 3000; # 300 KB
    my $res = AAPP::Loop::Runner::run(
        cmd   => [ $^X, '-e', 'while (<STDIN>) { print }' ],
        stdin => $big,
    );
    is( $res->{exit_code}, 0, 'echo exit 0' );
    is( length( $res->{stdout} ), length($big), 'all 300 KB echoed without deadlock' );
};

subtest 'stop() called from signal during wait() returns promptly (F9)' => sub {
    my $h = AAPP::Loop::Runner::start( cmd => [ $^X, '-e', 'sleep 30' ] );
    local $SIG{ALRM} = sub { AAPP::Loop::Runner::stop( $h, grace => 0.2 ) };
    alarm(1);
    my $res = AAPP::Loop::Runner::wait($h);
    alarm(0);
    ok( $res->{signaled}, 'wait returned after signal stop' );
    ok( !kill( 0, $h->{pid} ), 'stopped process is gone' );
};

subtest 'UTF-8 multi-byte character split across reads stays intact (F30)' => sub {
    my $dashes = "\x{2014}" x 20000; # 60,000 UTF-8 bytes, 20,000 chars
    my $res = AAPP::Loop::Runner::run(
        cmd   => [ $^X, '-e', 'while (<STDIN>) { print }' ],
        stdin => $dashes,
    );
    is( $res->{exit_code}, 0, 'utf8 echo exit 0' );
    is( length( $res->{stdout} ), 20000, '20000 em-dashes decoded cleanly without split-byte corruption' );
};

subtest 'build_isolated_cmd uses sudo -n -H -u and strict env allowlist' => sub {
    my $wrapped = AAPP::Loop::Runner::build_isolated_cmd(
        [ 'agy', '--no-server' ],
        {
            AAPP_LOOP_SIGN_SOCK      => '/tmp/sign.sock',
            AAPP_LIB                 => '/opt/aapp-kit/lib',
            AAPP_AGENT_VENDOR        => 'antigravity',
            AAPP_LOOP_PASSPHRASE_CMD => '/secret/pw',
            AWS_SECRET_ACCESS_KEY    => 'nope',
            GIT_CONFIG_COUNT         => 1,
            GIT_CONFIG_KEY_0         => 'safe.directory',
            GIT_CONFIG_VALUE_0       => '*',
        },
        'aapp-agent',
    );
    is_deeply(
        [ @$wrapped[ 0 .. 6 ] ],
        [ 'sudo', '-n', '-H', '-u', 'aapp-agent', '--', '/usr/bin/env' ],
        'wraps with sudo -n -H -u aapp-agent -- /usr/bin/env (no -E)'
    );
    my $joined = join( ' ', @$wrapped );
    like( $joined, qr/AAPP_LOOP_SIGN_SOCK=\/tmp\/sign\.sock/, 'allowlisted socket var forwarded' );
    like( $joined, qr/AAPP_LIB=\/opt\/aapp-kit\/lib/, 'allowlisted AAPP_LIB var forwarded' );
    like( $joined, qr/AAPP_AGENT_VENDOR=antigravity/, 'allowlisted agent var forwarded' );
    unlike( $joined, qr/PASSPHRASE/, 'secret passphrase var dropped' );
    unlike( $joined, qr/AWS_SECRET/, 'unrelated secret var dropped' );
    is_deeply( [ @$wrapped[ -2, -1 ] ], [ 'agy', '--no-server' ], 'original command preserved at end' );
};

subtest 'signal death yields 128 + sig exit_code' => sub {
    my $res = AAPP::Loop::Runner::run(
        cmd => [ $^X, '-e', 'kill TERM => $$' ],
    );
    is( $res->{signaled}, 1, 'signaled flag set on signal death' );
    ok( $res->{exit_code} > 128, "exit_code is 128+sig (got $res->{exit_code})" );
};

done_testing();
