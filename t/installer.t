#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use v5.26;

use Cwd            ();
use File::Basename ();
use File::Path     qw(make_path);
use File::Spec     ();
use File::Temp     qw(tempdir);
use Test::More;

BEGIN {
    use_ok('AAPP::Loop::Kit');
    use_ok('AAPP::Loop::Runner');
    use_ok('AAPP::Loop::State');
}

my $REPO_ROOT = Cwd::realpath( File::Basename::dirname( File::Basename::dirname($0) ) );
my $INSTALLER = File::Spec->catfile( $REPO_ROOT, 'scripts', 'install' );
my $LOOP_BIN  = File::Spec->catfile( $REPO_ROOT, 'aapp-loop' );

sub write_file
{
    my ( $path, $content, $mode ) = @_;
    make_path( File::Basename::dirname($path) );
    open( my $fh, '>:utf8', $path ) or die "write $path: $!";
    print {$fh} $content;
    close($fh);
    chmod( $mode, $path ) if defined $mode;
    return $path;
}

sub make_fake_kit
{
    my ($dir) = @_;
    write_file( "$dir/templates/pre-commit",      "#!/bin/sh\n", 0755 );
    write_file( "$dir/templates/seeds/AGENTS.md", "# rules\n",   0644 );
    write_file( "$dir/lib/AAPP/Runner.pm",        "package AAPP::Runner;\n1;\n", 0644 );
    write_file( "$dir/aapp",                      "#!/bin/sh\nexit 0\n", 0755 );
    return $dir;
}

sub run_installer
{
    my ( $args, $env ) = @_;
    return AAPP::Loop::Runner::run(
        cmd => [ $^X, $INSTALLER, @$args ],
        cwd => $REPO_ROOT,
        env => $env,
    );
}

subtest 'Installer script exists and is executable' => sub {
    ok( -f $INSTALLER, 'scripts/install exists' );
    ok( -x $INSTALLER, 'scripts/install is executable' );
};

subtest 'Argument validation refuses --flags, unknown args, and bad account names' => sub {
    my $r1 = run_installer( ['--dry-run'] );
    isnt( $r1->{exit_code}, 0, 'refuses --flags' );
    like( $r1->{stderr}, qr/bare tokens/i, 'advises bare tokens' );

    my $r2 = run_installer( ['bogus-token'] );
    isnt( $r2->{exit_code}, 0, 'refuses unknown token' );
    like( $r2->{stderr}, qr/unknown argument/i, 'reports unknown argument' );

    my $r3 = run_installer( [ 'prefix', '/tmp/x', 'loop_user', 'bad user!', 'dry-run' ] );
    isnt( $r3->{exit_code}, 0, 'refuses invalid username' );
    like( $r3->{stderr}, qr/invalid account name/i, 'reports invalid account name' );

    my $r4 = run_installer( [ 'uninstall', 'logroot', '/tmp/l', 'dry-run' ] );
    isnt( $r4->{exit_code}, 0, 'uninstall refuses install-only option logroot' );
};

subtest 'Non-root refusal without dry-run' => sub {
    SKIP: {
        skip 'running as UID 0', 2 if $> == 0;
        my $tmp = tempdir( CLEANUP => 1 );
        make_fake_kit("$tmp/prefix/share/aapp-kit");
        my $r = run_installer( [ 'prefix', "$tmp/prefix" ] );
        isnt( $r->{exit_code}, 0, 'refuses non-root install without dry-run' );
        like( $r->{stderr}, qr/root|UID 0/i, 'error mentions root / UID 0' );
    }
};

subtest 'Kit check: system kit, missing kit, and allow-dev-kit warning' => sub {
    my $tmp      = tempdir( CLEANUP => 1 );
    my $prefix   = "$tmp/prefix";
    my $sysconf  = "$tmp/etc/aapp";
    my $logroot  = "$tmp/var/log/aapp/loop";
    my $sudoers  = "$tmp/etc/sudoers.d/aapp-loop";
    my $dev_kit  = make_fake_kit("$tmp/dev-kit");
    my $empty    = "$tmp/empty-bin";
    make_path($empty);

    # 1. No kit at all -> refused.
    my $r_none = run_installer(
        [ 'prefix', $prefix, 'sysconf', $sysconf, 'logroot', $logroot, 'sudoers', $sudoers, 'dry-run' ],
        { PATH => $empty, HOME => "$tmp/nohome", XDG_DATA_HOME => "$tmp/noxdg" },
    );
    isnt( $r_none->{exit_code}, 0, 'refuses when no kit exists' );
    like( $r_none->{stderr}, qr/no AAPP kit found/i, 'missing kit diagnostic' );

    # 2. Only dev kit on PATH without allow-dev-kit -> refused naming kit path.
    my $r_dev_refuse = run_installer(
        [ 'prefix', $prefix, 'sysconf', $sysconf, 'logroot', $logroot, 'sudoers', $sudoers, 'dry-run' ],
        { PATH => "$dev_kit:$ENV{PATH}", HOME => "$tmp/nohome", XDG_DATA_HOME => "$tmp/noxdg" },
    );
    isnt( $r_dev_refuse->{exit_code}, 0, 'refuses dev kit without allow-dev-kit' );
    like( $r_dev_refuse->{stderr}, qr/\Q$dev_kit\E/, 'refusal names dev kit path' );
    like( $r_dev_refuse->{stderr}, qr/allow-dev-kit/i, 'refusal mentions allow-dev-kit' );

    # 3. Dev kit with allow-dev-kit -> succeeds in dry-run with trials-only warning.
    my $r_dev_ok = run_installer(
        [ 'prefix', $prefix, 'sysconf', $sysconf, 'logroot', $logroot, 'sudoers', $sudoers, 'allow-dev-kit', 'dry-run' ],
        { PATH => "$dev_kit:$ENV{PATH}", HOME => "$tmp/nohome", XDG_DATA_HOME => "$tmp/noxdg" },
    );
    is( $r_dev_ok->{exit_code}, 0, 'allow-dev-kit succeeds in dry-run' ) or diag( $r_dev_ok->{stderr} );
    like( $r_dev_ok->{stderr}, qr/\Q$dev_kit\E/, 'warning names dev kit path' );
    like( $r_dev_ok->{stderr}, qr/for trials only/i, 'warning states allow-dev-kit is for trials only' );
    like( $r_dev_ok->{stderr}, qr/\.git\/config/, 'warning explains guarded settings still come from .git/config' );
    like( $r_dev_ok->{stdout}, qr/kit:\s+dev\s+\(\Q$dev_kit\E\)/, 'dry-run reports detected dev kit' );
};

subtest 'Dry-run install and uninstall output, env defaults, and non-clobbering loop.conf' => sub {
    my $tmp     = tempdir( CLEANUP => 1 );
    my $prefix  = "$tmp/sys-prefix";
    my $sysconf = "$tmp/sys-conf";
    my $sudoers = "$tmp/sudoers.d/aapp-loop";
    my $sys_kit = make_fake_kit("$prefix/share/aapp-kit");

    # Default install subcommand omitted; honors AAPP_SYSTEM_PREFIX and AAPP_SYS_CONF_DIR.
    my $r = run_installer(
        [ 'sudoers', $sudoers, 'dry-run' ],
        { AAPP_SYSTEM_PREFIX => $prefix, AAPP_SYS_CONF_DIR => $sysconf },
    );
    is( $r->{exit_code}, 0, 'dry-run with system kit exits 0' ) or diag( $r->{stderr} );
    is( $r->{stderr}, '', 'dry-run with system kit emits no warnings on stderr' );
    my $out = $r->{stdout};
    like( $out, qr/kit:\s+system\s+\(\Q$sys_kit\E\)/, 'reports detected system kit' );
    like( $out, qr/root:root.*\Q$prefix\/share\/aapp-loop\E/, 'installs root:root into <prefix>/share/aapp-loop' );
    like( $out, qr/symlink.*\Q$prefix\/bin\/aapp-loop\E.*\Q$prefix\/share\/aapp-loop\/aapp-loop\E/, 'creates bin symlink' );
    like( $out, qr/create '\Q$sysconf\/loop.conf\E'.*\[logs\]\.dir = \/var\/log\/aapp\/loop/, 'seeds loop.conf with [logs].dir' );
    like( $out, qr/0700,\s+aapp-loop:aapp-loop/, 'sets 0700 loop_user:loop_user on logroot' );
    like( $out, qr/\/var\/log\/aapp\/kit\.log/, 'mentions aapp group membership for /var/log/aapp/kit.log' );
    if ( $out =~ /escalator:\s+sudo\b/ ) {
        like( $out, qr/Defaults:aapp-loop !use_pty/, 'sudoers disables use_pty' );
        like( $out, qr/aapp-loop ALL=\(aapp-agent\) NOPASSWD: \/usr\/bin\/env, \/bin\/kill/, 'sudoers narrows NOPASSWD to env and kill' );
        like( $out, qr/visudo -cf/, 'validates sudoers with visudo -cf' );
    }
    else {
        like( $out, qr/permit nopass aapp-loop as aapp-agent cmd \/usr\/bin\/env/, 'prints doas env rule' );
        like( $out, qr/permit nopass aapp-loop as aapp-agent cmd \/bin\/kill/,    'prints doas kill rule' );
    }

    # Existing loop.conf is preserved.
    write_file( "$sysconf/loop.conf", "# operator config\n", 0644 );
    my $r_keep = run_installer(
        [ 'install', 'prefix', $prefix, 'sysconf', $sysconf, 'sudoers', $sudoers, 'dry-run' ],
    );
    is( $r_keep->{exit_code}, 0, 'explicit install dry-run exits 0' ) or diag( $r_keep->{stderr} );
    like( $r_keep->{stdout}, qr/keep existing '\Q$sysconf\/loop.conf\E'/, 'does not clobber existing loop.conf' );

    # Uninstall dry-run removes share dir, matching symlink, and sudoers; keeps users/configs/logs.
    make_path( "$prefix/share/aapp-loop", "$prefix/bin" );
    symlink( "$prefix/share/aapp-loop/aapp-loop", "$prefix/bin/aapp-loop" ) or die $!;
    write_file( $sudoers, "# rules\n", 0644 );
    my $r_un = run_installer( [ 'uninstall', 'prefix', $prefix, 'sudoers', $sudoers, 'dry-run' ] );
    is( $r_un->{exit_code}, 0, 'uninstall dry-run exits 0' ) or diag( $r_un->{stderr} );
    like( $r_un->{stdout}, qr/remove symlink '\Q$prefix\/bin\/aapp-loop\E'/, 'plans to remove matching symlink' );
    like( $r_un->{stdout}, qr/remove directory '\Q$prefix\/share\/aapp-loop\E'/, 'plans to remove share dir' );
    like( $r_un->{stdout}, qr/remove '\Q$sudoers\E'/, 'plans to remove sudoers' );
    like( $r_un->{stdout}, qr/kept users, configs.*logs.*intact/i, 'explicitly keeps users, configs, and logs' );

    # Uninstall skips symlink pointing outside <prefix>/share/aapp-loop.
    unlink("$prefix/bin/aapp-loop");
    symlink( '/bin/true', "$prefix/bin/aapp-loop" ) or die $!;
    my $r_un2 = run_installer( [ 'uninstall', 'prefix', $prefix, 'sudoers', $sudoers, 'dry-run' ] );
    is( $r_un2->{exit_code}, 0, 'uninstall dry-run with foreign symlink exits 0' );
    like( $r_un2->{stdout}, qr/skip '\Q$prefix\/bin\/aapp-loop\E'/, 'skips foreign symlink' );
};

subtest 'aapp-loop invoked through symlink resolves lib/ under realpath target' => sub {
    my $tmp = tempdir( CLEANUP => 1 );
    my $lnk = "$tmp/aapp-loop";
    symlink( $LOOP_BIN, $lnk ) or die "symlink: $!";

    my $res = AAPP::Loop::Runner::run(
        cmd => [ $^X, $lnk ],
        cwd => $tmp,
    );
    is( $res->{exit_code}, 1, 'exits 1 on missing command (loaded AAPP::Loop cleanly)' );
    like( $res->{stderr}, qr/usage:\s+aapp-loop/, 'prints CLI usage rather than @INC failure' );
    unlike( $res->{stderr}, qr/Can't locate AAPP\/Loop\.pm/, 'found AAPP::Loop via symlink realpath' );
};

subtest 'Kit::find_kit prefers P-263 system kit over stale home kit' => sub {
    my $tmp      = tempdir( CLEANUP => 1 );
    my $sys_pref = "$tmp/usr-local";
    my $sys_kit  = make_fake_kit("$sys_pref/share/aapp-kit");
    my $home_kit = make_fake_kit("$tmp/xdg/aapp-kit");
    my $bin      = "$sys_pref/bin";
    make_path($bin);

    # Case 1: symlinked /usr/local/bin/aapp -> /usr/local/share/aapp-kit/aapp
    symlink( "$sys_kit/aapp", "$bin/aapp" ) or die "symlink: $!";
    {
        local $ENV{PATH}               = $bin;
        local $ENV{XDG_DATA_HOME}      = "$tmp/xdg";
        local $ENV{HOME}               = "$tmp/home";
        local $ENV{AAPP_SYSTEM_PREFIX} = $sys_pref;
        my ( $ok, $base, $err ) = AAPP::Loop::Kit::find_kit();
        ok( $ok, 'find_kit succeeds with symlinked system kit' ) or diag($err);
        is( $base, Cwd::realpath($sys_kit), 'symlinked system kit takes precedence over stale XDG home kit' );
    }

    # Case 2: non-symlink wrapper on PATH + system kit at AAPP_SYSTEM_PREFIX/share/aapp-kit
    unlink("$bin/aapp");
    write_file( "$bin/aapp", "#!/bin/sh\nexit 0\n", 0755 );
    {
        local $ENV{PATH}               = $bin;
        local $ENV{XDG_DATA_HOME}      = "$tmp/xdg";
        local $ENV{HOME}               = "$tmp/home";
        local $ENV{AAPP_SYSTEM_PREFIX} = $sys_pref;
        my ( $ok, $base, $err ) = AAPP::Loop::Kit::find_kit();
        ok( $ok, 'find_kit succeeds with AAPP_SYSTEM_PREFIX system kit' ) or diag($err);
        is( $base, Cwd::realpath($sys_kit), 'AAPP_SYSTEM_PREFIX system kit takes precedence over stale XDG home kit' );
    }

    # Case 3: no system kit -> falls back to XDG home kit.
    {
        local $ENV{PATH}               = $bin;
        local $ENV{XDG_DATA_HOME}      = "$tmp/xdg";
        local $ENV{HOME}               = "$tmp/home";
        local $ENV{AAPP_SYSTEM_PREFIX} = "$tmp/no-sys-prefix";
        my ( $ok, $base, $err ) = AAPP::Loop::Kit::find_kit();
        ok( $ok, 'find_kit falls back to XDG home kit when no system kit exists' ) or diag($err);
        is( $base, Cwd::realpath($home_kit), 'returns XDG home kit as fallback' );
    }
};

subtest 'State::default_log_root aligns UID-0 default to /var/log/aapp/loop' => sub {
    if ( $> == 0 ) {
        is( AAPP::Loop::State::default_log_root(), '/var/log/aapp/loop', 'UID 0 log root is /var/log/aapp/loop' );
    }
    else {
        local $ENV{XDG_STATE_HOME} = '/tmp/xdg-state';
        is( AAPP::Loop::State::default_log_root(), '/tmp/xdg-state/aapp/loop', 'unprivileged uses XDG_STATE_HOME/aapp/loop' );
        open( my $fh, '<:utf8', File::Spec->catfile( $REPO_ROOT, 'lib', 'AAPP', 'Loop', 'State.pm' ) ) or die $!;
        my $src = do { local $/; <$fh> };
        close($fh);
        like( $src, qr{return\s+'/var/log/aapp/loop'\s+if\s+\$>\s*==\s*0;}, 'UID-0 default_log_root is /var/log/aapp/loop' );
    }
};

done_testing();
