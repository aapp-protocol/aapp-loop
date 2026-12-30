package AAPP::Loop::OS;

use strict;
use warnings;
use utf8;
use v5.26;

use File::Basename ();
use File::Spec     ();
use POSIX          ();

our $OS = detect();

my %STD_DIRS = (
    freebsd => [ '/usr/local/bin', '/usr/local/sbin', '/usr/bin', '/usr/sbin', '/bin', '/sbin' ],
    default => [ '/usr/bin', '/usr/sbin', '/bin', '/sbin', '/usr/local/bin', '/usr/local/sbin' ],
);

my $ALLOW_ENV_RE = qr/\A(?:
    GIT_CONFIG_COUNT
  | GIT_CONFIG_KEY_\d+
  | GIT_CONFIG_VALUE_\d+
  | AAPP_LOOP_SIGN_SOCK
  | AAPP_LIB
  | AAPP_AGENT_[A-Z0-9_]+
  | REPO_ROOT
  | AAPP_REPO_ROOT
  | PATH
  | LANG
  | LC_[A-Z0-9_]+
  | TERM
  | HOME
  | XDG_[A-Z0-9_]+
)\z/x;

# Usage     : my $os = AAPP::Loop::OS::detect($uname_s)
# Purpose   : Detects and normalizes the operating system name to one of
#             'linux', 'freebsd', 'openbsd', 'darwin', or 'unknown'.
# Returns   : Normalized OS string.
sub detect
{
    my ($uname_s) = @_;
    if ( !defined $uname_s || $uname_s eq '' ) {
        my ($sysname) = eval { POSIX::uname() };
        $uname_s = ( defined $sysname && $sysname ne '' ) ? $sysname : $^O;
    }
    return 'linux'   if $uname_s =~ /\Alinux/i;
    return 'freebsd' if $uname_s =~ /\Afreebsd/i;
    return 'openbsd' if $uname_s =~ /\Aopenbsd/i;
    return 'darwin'  if $uname_s =~ /\Adarwin/i;
    return 'unknown';
}

# Usage     : my $path = AAPP::Loop::OS::find_tool($name, $os, %opt)
# Purpose   : Searches PATH followed by OS-ordered standard directories for an
#             executable tool so commands are found even under a minimal PATH.
# Returns   : Full path string, or undef if not found.
sub find_tool
{
    my ( $name, $os, %opt ) = @_;
    return if !defined $name || $name eq '';
    $os //= $OS;

    my $path_env = exists $opt{path} ? ( $opt{path} // '' ) : ( $ENV{PATH} // '' );
    my $std_dirs = $opt{search_dirs} // ( $STD_DIRS{$os} // $STD_DIRS{default} );

    my %seen;
    my @dirs;
    for my $d ( split( /:/, $path_env ), @$std_dirs ) {
        next if !defined $d || $d eq '';
        next if $seen{$d}++;
        push @dirs, $d;
    }

    for my $dir (@dirs) {
        my $candidate = File::Spec->catfile( $dir, $name );
        return $candidate if -f $candidate && -x $candidate;
    }
    return;
}

# Usage     : my $path = AAPP::Loop::OS::sudoers_path($os)
# Purpose   : Returns the default sudoers drop-in path for aapp-loop on the given OS.
# Returns   : Path string.
sub sudoers_path
{
    my ($os) = @_;
    $os //= $OS;
    return '/usr/local/etc/sudoers.d/aapp-loop' if $os eq 'freebsd';
    return '/etc/sudoers.d/aapp-loop';
}

# Usage     : my $path = AAPP::Loop::OS::doas_conf_path($os)
# Purpose   : Returns the default doas.conf path for the given OS.
# Returns   : Path string.
sub doas_conf_path
{
    my ($os) = @_;
    $os //= $OS;
    return '/usr/local/etc/doas.conf' if $os eq 'freebsd';
    return '/etc/doas.conf';
}

# Usage     : my $path = AAPP::Loop::OS::env_bin($os)
# Purpose   : Returns the canonical env executable path for the given OS.
# Returns   : Path string.
sub env_bin
{
    my ($os) = @_;
    return '/usr/bin/env';
}

# Usage     : my $path = AAPP::Loop::OS::kill_bin($os)
# Purpose   : Returns the canonical kill executable path for the given OS.
# Returns   : Path string.
sub kill_bin
{
    my ($os) = @_;
    return '/bin/kill';
}

# Usage     : my ($kind, $path) = AAPP::Loop::OS::resolve_escalator($os, %opt)
# Purpose   : Locates the privilege-switch tool ('sudo' or 'doas') for the OS,
#             failing closed when neither is installed.
# Returns   : ($kind, $path) in list context, or $kind in scalar context.
sub resolve_escalator
{
    my ( $os, %opt ) = @_;
    $os //= $OS;

    my @order = ( $os eq 'freebsd' || $os eq 'openbsd' )
        ? ( 'doas', 'sudo' )
        : ( 'sudo', 'doas' );

    for my $cand (@order) {
        my $found = find_tool( $cand, $os, %opt );
        if ( defined $found ) {
            return wantarray ? ( $cand, $found ) : $cand;
        }
    }
    die "aapp-loop: neither sudo nor doas found on this system (os=$os)\n";
}

sub _escalator_for_cmd
{
    my ( $os, %opt ) = @_;
    if ( defined $opt{escalator} && $opt{escalator} ne '' ) {
        my $bin  = $opt{escalator};
        my $kind = File::Basename::basename($bin);
        die "aapp-loop: unsupported privilege-switch tool '$bin' (expected sudo or doas)\n"
            unless $kind eq 'sudo' || $kind eq 'doas';
        return ( $kind, $bin );
    }

    my ( $kind, $path ) = resolve_escalator( $os, %opt );
    if ( !exists $opt{path} && !exists $opt{search_dirs} ) {
        for my $dir ( split( /:/, $ENV{PATH} // '' ) ) {
            next if !defined $dir || $dir eq '';
            my $cand = File::Spec->catfile( $dir, $kind );
            return ( $kind, $kind ) if -f $cand && -x $cand;
        }
    }
    return ( $kind, $path );
}

# Usage     : my $argv = AAPP::Loop::OS::build_user_swap_cmd(\@cmd, \%env, $user, %opt)
# Purpose   : Wraps a command in sudo or doas with an explicit non-secret env allowlist
#             passed via env(1) (no shell, no sudo -E).
# Returns   : Arrayref command list.
sub build_user_swap_cmd
{
    my ( $cmd, $env, $user, %opt ) = @_;
    return [ @$cmd ] if !defined $user || $user eq '';

    my $os = $opt{os} // $OS;
    my ( $kind, $bin ) = _escalator_for_cmd( $os, %opt );
    my $env_exe = $opt{env_bin} // env_bin($os);

    my @kv;
    if ( ref $env eq 'HASH' ) {
        for my $k ( sort keys %$env ) {
            next unless defined $env->{$k};
            next unless $k =~ $ALLOW_ENV_RE;
            push @kv, "$k=$env->{$k}";
        }
    }

    if ( $kind eq 'sudo' ) {
        return [ $bin, '-n', '-H', '-u', $user, '--', $env_exe, @kv, @$cmd ];
    }
    return [ $bin, '-n', '-u', $user, '--', $env_exe, @kv, @$cmd ];
}

# Usage     : my $argv = AAPP::Loop::OS::build_user_kill_cmd($sig, $target_pid, $user, %opt)
# Purpose   : Builds the sudo or doas command to deliver a signal to an isolated
#             process or process group using kill(1).
# Returns   : Arrayref command list.
sub build_user_kill_cmd
{
    my ( $sig, $target_pid, $user, %opt ) = @_;
    die "aapp-loop: build_user_kill_cmd requires signal, pid, and user\n"
        if !defined $sig || $sig eq '' || !defined $target_pid || $target_pid eq '' || !defined $user || $user eq '';

    my $os = $opt{os} // $OS;
    my ( $kind, $bin ) = _escalator_for_cmd( $os, %opt );
    my $kill_exe = $opt{kill_bin} // kill_bin($os);

    return [ $bin, '-n', '-u', $user, '--', $kill_exe, "-$sig", '--', "$target_pid" ];
}

# Usage     : my $argv = AAPP::Loop::OS::group_add_cmd($group, $os, %opt)
# Purpose   : Builds the OS-specific command to create a system group, failing closed
#             with manual instructions when unsupported or when tools are absent.
# Returns   : Arrayref command list.
sub group_add_cmd
{
    my ( $group, $os, %opt ) = @_;
    die "aapp-loop: group_add_cmd requires a group name\n" if !defined $group || $group eq '';
    $os //= $OS;

    if ( $os eq 'linux' ) {
        my $bin = find_tool( 'groupadd', $os, %opt )
            or die "aapp-loop: 'groupadd' not found; create system group '$group' manually and re-run\n";
        return [ $bin, '--system', $group ];
    }
    if ( $os eq 'freebsd' ) {
        my $bin = find_tool( 'pw', $os, %opt )
            or die "aapp-loop: 'pw' not found; create group '$group' manually and re-run\n";
        return [ $bin, 'groupadd', $group ];
    }
    if ( $os eq 'openbsd' ) {
        my $bin = find_tool( 'groupadd', $os, %opt )
            or die "aapp-loop: 'groupadd' not found; create group '$group' manually and re-run\n";
        return [ $bin, $group ];
    }
    die "aapp-loop: automatic group creation is not supported on '$os'; create group '$group' manually and re-run\n";
}

# Usage     : my $argv = AAPP::Loop::OS::user_add_cmd($user, $group, $os, %opt)
# Purpose   : Builds the OS-specific command to create a system user with a minimal
#             home directory, failing closed when unsupported or tools are absent.
# Returns   : Arrayref command list.
sub user_add_cmd
{
    my ( $user, $group, $os, %opt ) = @_;
    die "aapp-loop: user_add_cmd requires user and group names\n"
        if !defined $user || $user eq '' || !defined $group || $group eq '';
    $os //= $OS;

    if ( $os eq 'linux' ) {
        my $bin = find_tool( 'useradd', $os, %opt )
            or die "aapp-loop: 'useradd' not found; create system user '$user' (group '$group') manually and re-run\n";
        return [ $bin, '--system', '--gid', $group, '--create-home', '--shell', '/bin/sh', $user ];
    }
    if ( $os eq 'freebsd' ) {
        my $bin = find_tool( 'pw', $os, %opt )
            or die "aapp-loop: 'pw' not found; create user '$user' (group '$group') manually and re-run\n";
        return [ $bin, 'useradd', $user, '-g', $group, '-m', '-s', '/bin/sh' ];
    }
    if ( $os eq 'openbsd' ) {
        my $bin = find_tool( 'useradd', $os, %opt )
            or die "aapp-loop: 'useradd' not found; create user '$user' (group '$group') manually and re-run\n";
        return [ $bin, '-g', $group, '-m', '-s', '/bin/sh', $user ];
    }
    die "aapp-loop: automatic user creation is not supported on '$os'; create user '$user' (group '$group') manually and re-run\n";
}

# Usage     : my $argv = AAPP::Loop::OS::group_add_member_cmd($group, $user, $os, %opt)
# Purpose   : Builds the OS-specific command to add an existing user to a supplementary
#             group, failing closed when unsupported or when tools are absent.
# Returns   : Arrayref command list.
sub group_add_member_cmd
{
    my ( $group, $user, $os, %opt ) = @_;
    die "aapp-loop: group_add_member_cmd requires group and user names\n"
        if !defined $group || $group eq '' || !defined $user || $user eq '';
    $os //= $OS;

    if ( $os eq 'linux' ) {
        my $bin = find_tool( 'usermod', $os, %opt )
            or die "aapp-loop: 'usermod' not found; add user '$user' to group '$group' manually and re-run\n";
        return [ $bin, '-aG', $group, $user ];
    }
    if ( $os eq 'freebsd' ) {
        my $bin = find_tool( 'pw', $os, %opt )
            or die "aapp-loop: 'pw' not found; add user '$user' to group '$group' manually and re-run\n";
        return [ $bin, 'groupmod', $group, '-m', $user ];
    }
    if ( $os eq 'openbsd' ) {
        my $bin = find_tool( 'usermod', $os, %opt )
            or die "aapp-loop: 'usermod' not found; add user '$user' to group '$group' manually and re-run\n";
        return [ $bin, '-G', $group, $user ];
    }
    die "aapp-loop: automatic group membership update is not supported on '$os'; add user '$user' to group '$group' manually and re-run\n";
}

1;
