#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use v5.26;

use File::Spec ();
use File::Temp qw(tempdir);
use Test::More;

BEGIN {
    use_ok('AAPP::Loop::OS');
}

sub make_exe
{
    my ( $dir, $name ) = @_;
    my $path = File::Spec->catfile( $dir, $name );
    open( my $fh, '>', $path ) or die "write $path: $!";
    print {$fh} "#!/bin/sh\nexit 0\n";
    close($fh);
    chmod( 0755, $path ) or die "chmod $path: $!";
    return $path;
}

subtest 'OS detection normalizes uname strings' => sub {
    is( AAPP::Loop::OS::detect('Linux'),      'linux',   'Linux -> linux' );
    is( AAPP::Loop::OS::detect('linux'),      'linux',   'linux -> linux' );
    is( AAPP::Loop::OS::detect('FreeBSD'),    'freebsd', 'FreeBSD -> freebsd' );
    is( AAPP::Loop::OS::detect('OpenBSD'),    'openbsd', 'OpenBSD -> openbsd' );
    is( AAPP::Loop::OS::detect('Darwin'),     'darwin',  'Darwin -> darwin' );
    is( AAPP::Loop::OS::detect('SunOS'),      'unknown', 'SunOS -> unknown' );
    is( AAPP::Loop::OS::detect('Plan9'),      'unknown', 'Plan9 -> unknown' );
    ok( defined $AAPP::Loop::OS::OS && $AAPP::Loop::OS::OS ne '', 'package global $OS is initialized' );
};

subtest 'OS-specific paths' => sub {
    is( AAPP::Loop::OS::sudoers_path('linux'),   '/etc/sudoers.d/aapp-loop',           'linux sudoers path' );
    is( AAPP::Loop::OS::sudoers_path('darwin'),  '/etc/sudoers.d/aapp-loop',           'darwin sudoers path' );
    is( AAPP::Loop::OS::sudoers_path('freebsd'), '/usr/local/etc/sudoers.d/aapp-loop', 'freebsd sudoers path' );

    is( AAPP::Loop::OS::doas_conf_path('freebsd'), '/usr/local/etc/doas.conf', 'freebsd doas.conf path' );
    is( AAPP::Loop::OS::doas_conf_path('openbsd'), '/etc/doas.conf',           'openbsd doas.conf path' );
    is( AAPP::Loop::OS::doas_conf_path('linux'),   '/etc/doas.conf',           'linux doas.conf path' );

    is( AAPP::Loop::OS::env_bin('linux'),    '/usr/bin/env', 'env_bin' );
    is( AAPP::Loop::OS::kill_bin('freebsd'), '/bin/kill',    'kill_bin' );
};

subtest 'find_tool searches PATH then OS-ordered standard dirs' => sub {
    my $tmp = tempdir( CLEANUP => 1 );
    my $d1  = "$tmp/local_bin";
    my $d2  = "$tmp/usr_bin";
    mkdir($d1) or die $!;
    mkdir($d2) or die $!;
    my $t1 = make_exe( $d1, 'visudo' );
    my $t2 = make_exe( $d2, 'visudo' );

    my $got_first = AAPP::Loop::OS::find_tool( 'visudo', 'freebsd', path => '', search_dirs => [ $d1, $d2 ] );
    is( $got_first, $t1, 'returns first match in search_dirs order' );

    my $got_path = AAPP::Loop::OS::find_tool( 'visudo', 'linux', path => $d2, search_dirs => [$d1] );
    is( $got_path, $t2, 'PATH takes precedence over standard dirs' );

    my $missing = AAPP::Loop::OS::find_tool( 'no-such-tool-xyz', 'linux', path => '', search_dirs => [ $d1, $d2 ] );
    is( $missing, undef, 'returns undef when tool not found' );
};

subtest 'resolve_escalator prefers sudo on linux/darwin, doas on freebsd/openbsd, fails closed if missing' => sub {
    my $tmp      = tempdir( CLEANUP => 1 );
    my $both_dir = "$tmp/both";
    my $sudo_dir = "$tmp/sudo_only";
    my $doas_dir = "$tmp/doas_only";
    my $empty    = "$tmp/empty";
    mkdir($_) or die $! for ( $both_dir, $sudo_dir, $doas_dir, $empty );
    make_exe( $both_dir, 'sudo' );
    make_exe( $both_dir, 'doas' );
    make_exe( $sudo_dir, 'sudo' );
    make_exe( $doas_dir, 'doas' );

    my ( $k_lin, $p_lin ) = AAPP::Loop::OS::resolve_escalator( 'linux', path => '', search_dirs => [$both_dir] );
    is( $k_lin, 'sudo',            'linux prefers sudo' );
    is( $p_lin, "$both_dir/sudo",  'linux returns sudo path' );

    my ($k_lin_fb) = AAPP::Loop::OS::resolve_escalator( 'linux', path => '', search_dirs => [$doas_dir] );
    is( $k_lin_fb, 'doas', 'linux falls back to doas when sudo absent' );

    my ($k_dar) = AAPP::Loop::OS::resolve_escalator( 'darwin', path => '', search_dirs => [$both_dir] );
    is( $k_dar, 'sudo', 'darwin prefers sudo' );

    my ( $k_fbsd, $p_fbsd ) = AAPP::Loop::OS::resolve_escalator( 'freebsd', path => '', search_dirs => [$both_dir] );
    is( $k_fbsd, 'doas',           'freebsd prefers doas' );
    is( $p_fbsd, "$both_dir/doas", 'freebsd returns doas path' );

    my ($k_fbsd_fb) = AAPP::Loop::OS::resolve_escalator( 'freebsd', path => '', search_dirs => [$sudo_dir] );
    is( $k_fbsd_fb, 'sudo', 'freebsd falls back to sudo when doas absent' );

    my ($k_obsd) = AAPP::Loop::OS::resolve_escalator( 'openbsd', path => '', search_dirs => [$both_dir] );
    is( $k_obsd, 'doas', 'openbsd prefers doas' );

    eval { AAPP::Loop::OS::resolve_escalator( 'linux', path => '', search_dirs => [$empty] ) };
    like( $@, qr/neither sudo nor doas/i, 'fails closed when neither sudo nor doas exists' );
};

subtest 'build_user_swap_cmd and build_user_kill_cmd for sudo and doas' => sub {
    my $env = {
        AAPP_LOOP_SIGN_SOCK      => '/tmp/sign.sock',
        AAPP_LIB                 => '/usr/local/share/aapp-kit/lib',
        AAPP_AGENT_VENDOR        => 'antigravity',
        AAPP_LOOP_PASSPHRASE_CMD => '/secret/pw',
        AWS_SECRET_ACCESS_KEY    => 'nope',
        GIT_CONFIG_COUNT         => 1,
        GIT_CONFIG_KEY_0         => 'safe.directory',
        GIT_CONFIG_VALUE_0       => '*',
    };

    my $raw = AAPP::Loop::OS::build_user_swap_cmd( [ 'agy', 'models' ], $env, '' );
    is_deeply( $raw, [ 'agy', 'models' ], 'empty user returns command unchanged' );

    my $sudo_cmd = AAPP::Loop::OS::build_user_swap_cmd(
        [ 'agy', '--no-server' ],
        $env,
        'aapp-agent',
        escalator => '/usr/bin/sudo',
    );
    is_deeply(
        [ @$sudo_cmd[ 0 .. 6 ] ],
        [ '/usr/bin/sudo', '-n', '-H', '-u', 'aapp-agent', '--', '/usr/bin/env' ],
        'sudo command uses -n -H -u -- /usr/bin/env'
    );
    my $sudo_str = join( ' ', @$sudo_cmd );
    like( $sudo_str, qr/AAPP_LOOP_SIGN_SOCK=\/tmp\/sign\.sock/, 'sudo forwards allowlisted socket var' );
    unlike( $sudo_str, qr/PASSPHRASE|AWS_SECRET/, 'sudo strips secrets' );
    is_deeply( [ @$sudo_cmd[ -2, -1 ] ], [ 'agy', '--no-server' ], 'sudo preserves command args' );

    my $doas_cmd = AAPP::Loop::OS::build_user_swap_cmd(
        [ 'agy', '--no-server' ],
        $env,
        'aapp-agent',
        escalator => '/usr/local/bin/doas',
    );
    is_deeply(
        [ @$doas_cmd[ 0 .. 5 ] ],
        [ '/usr/local/bin/doas', '-n', '-u', 'aapp-agent', '--', '/usr/bin/env' ],
        'doas command uses -n -u -- /usr/bin/env (no -H)'
    );
    # Allowlisted env KV pairs are identical between sudo and doas.
    is_deeply(
        [ @$sudo_cmd[ 7 .. $#$sudo_cmd ] ],
        [ @$doas_cmd[ 6 .. $#$doas_cmd ] ],
        'sudo and doas produce identical allowlisted env and command tail'
    );

    my $sudo_kill = AAPP::Loop::OS::build_user_kill_cmd( 'TERM', -1234, 'aapp-agent', escalator => '/usr/bin/sudo' );
    is_deeply(
        $sudo_kill,
        [ '/usr/bin/sudo', '-n', '-u', 'aapp-agent', '--', '/bin/kill', '-TERM', '--', '-1234' ],
        'sudo kill command'
    );

    my $doas_kill = AAPP::Loop::OS::build_user_kill_cmd( 'KILL', -1234, 'aapp-agent', escalator => '/usr/local/bin/doas' );
    is_deeply(
        $doas_kill,
        [ '/usr/local/bin/doas', '-n', '-u', 'aapp-agent', '--', '/bin/kill', '-KILL', '--', '-1234' ],
        'doas kill command'
    );

    eval { AAPP::Loop::OS::build_user_swap_cmd( ['true'], {}, 'aapp-agent', escalator => '/bin/su' ) };
    like( $@, qr/unsupported/i, 'refuses unsupported escalator' );
};

subtest 'OS account helpers across linux, freebsd, openbsd, darwin, unknown' => sub {
    my $tmp = tempdir( CLEANUP => 1 );
    my $bin = "$tmp/bin";
    my $emp = "$tmp/empty";
    mkdir($bin) or die $!;
    mkdir($emp) or die $!;
    make_exe( $bin, $_ ) for qw(groupadd useradd usermod pw);

    is_deeply(
        AAPP::Loop::OS::group_add_cmd( 'aapp-loop', 'linux', path => '', search_dirs => [$bin] ),
        [ "$bin/groupadd", '--system', 'aapp-loop' ],
        'linux group_add_cmd'
    );
    is_deeply(
        AAPP::Loop::OS::user_add_cmd( 'aapp-agent', 'aapp-loop', 'linux', path => '', search_dirs => [$bin] ),
        [ "$bin/useradd", '--system', '--gid', 'aapp-loop', '--create-home', '--shell', '/bin/sh', 'aapp-agent' ],
        'linux user_add_cmd'
    );
    is_deeply(
        AAPP::Loop::OS::group_add_member_cmd( 'aapp', 'aapp-agent', 'linux', path => '', search_dirs => [$bin] ),
        [ "$bin/usermod", '-aG', 'aapp', 'aapp-agent' ],
        'linux group_add_member_cmd'
    );

    is_deeply(
        AAPP::Loop::OS::group_add_cmd( 'aapp-loop', 'freebsd', path => '', search_dirs => [$bin] ),
        [ "$bin/pw", 'groupadd', 'aapp-loop' ],
        'freebsd group_add_cmd uses pw'
    );
    is_deeply(
        AAPP::Loop::OS::user_add_cmd( 'aapp-agent', 'aapp-loop', 'freebsd', path => '', search_dirs => [$bin] ),
        [ "$bin/pw", 'useradd', 'aapp-agent', '-g', 'aapp-loop', '-m', '-s', '/bin/sh' ],
        'freebsd user_add_cmd uses pw'
    );
    is_deeply(
        AAPP::Loop::OS::group_add_member_cmd( 'aapp', 'aapp-agent', 'freebsd', path => '', search_dirs => [$bin] ),
        [ "$bin/pw", 'groupmod', 'aapp', '-m', 'aapp-agent' ],
        'freebsd group_add_member_cmd uses pw'
    );

    is_deeply(
        AAPP::Loop::OS::group_add_cmd( 'aapp-loop', 'openbsd', path => '', search_dirs => [$bin] ),
        [ "$bin/groupadd", 'aapp-loop' ],
        'openbsd group_add_cmd'
    );
    is_deeply(
        AAPP::Loop::OS::user_add_cmd( 'aapp-agent', 'aapp-loop', 'openbsd', path => '', search_dirs => [$bin] ),
        [ "$bin/useradd", '-g', 'aapp-loop', '-m', '-s', '/bin/sh', 'aapp-agent' ],
        'openbsd user_add_cmd'
    );
    is_deeply(
        AAPP::Loop::OS::group_add_member_cmd( 'aapp', 'aapp-agent', 'openbsd', path => '', search_dirs => [$bin] ),
        [ "$bin/usermod", '-G', 'aapp', 'aapp-agent' ],
        'openbsd group_add_member_cmd'
    );

    for my $unsupported (qw(darwin unknown)) {
        eval { AAPP::Loop::OS::group_add_cmd( 'aapp-loop', $unsupported, path => '', search_dirs => [$bin] ) };
        like( $@, qr/manually/i, "$unsupported group_add_cmd fails closed with manual instructions" );

        eval { AAPP::Loop::OS::user_add_cmd( 'aapp-agent', 'aapp-loop', $unsupported, path => '', search_dirs => [$bin] ) };
        like( $@, qr/manually/i, "$unsupported user_add_cmd fails closed with manual instructions" );

        eval { AAPP::Loop::OS::group_add_member_cmd( 'aapp', 'aapp-agent', $unsupported, path => '', search_dirs => [$bin] ) };
        like( $@, qr/manually/i, "$unsupported group_add_member_cmd fails closed with manual instructions" );
    }

    eval { AAPP::Loop::OS::group_add_cmd( 'aapp-loop', 'linux', path => '', search_dirs => [$emp] ) };
    like( $@, qr/groupadd.*not found/i, 'linux group_add_cmd fails closed when groupadd missing' );

    eval { AAPP::Loop::OS::user_add_cmd( 'aapp-agent', 'aapp-loop', 'freebsd', path => '', search_dirs => [$emp] ) };
    like( $@, qr/pw.*not found/i, 'freebsd user_add_cmd fails closed when pw missing' );
};

done_testing();
