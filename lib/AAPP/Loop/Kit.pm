package AAPP::Loop::Kit;

use strict;
use warnings;
use utf8;
use v5.26;

use Cwd            ();
use Digest::SHA    ();
use File::Basename ();
use File::Spec     ();

# Usage     : my ($ok, $base, $err) = AAPP::Loop::Kit::find_kit($explicit_path)
# Purpose   : Finds the AAPP kit directory from an explicit path, else from `aapp` on PATH
#             (matching how `aapp` itself locates its kit).
# Returns   : (1, $base, undef) on success, or (0, undef, $error).
sub find_kit
{
    my ($explicit) = @_;
    if ( defined $explicit && $explicit ne '' ) {
        my $real = Cwd::realpath($explicit);
        if ( defined $real && is_kit($real) ) {
            return ( 1, $real, undef );
        }
        return ( 0, undef, "no AAPP kit found at '$explicit'" );
    }

    my $aapp = find_in_path('aapp');
    if ( !defined $aapp ) {
        return ( 0, undef, "'aapp' not found on PATH; pass kit <path>" );
    }

    my $script_dir = File::Spec->rel2abs( File::Basename::dirname($aapp) );
    return ( 1, $script_dir, undef ) if is_kit($script_dir);

    my $real_bin = Cwd::realpath($aapp);
    my $real_dir = defined $real_bin ? File::Basename::dirname($real_bin) : undef;
    return ( 1, $real_dir, undef ) if defined $real_dir && is_kit($real_dir);

    my $sys_prefix = ( defined $ENV{AAPP_SYSTEM_PREFIX} && $ENV{AAPP_SYSTEM_PREFIX} ne '' )
        ? $ENV{AAPP_SYSTEM_PREFIX}
        : '/usr/local';
    my $sys_kit = File::Spec->catdir( $sys_prefix, 'share', 'aapp-kit' );
    if ( is_kit($sys_kit) ) {
        my $real = Cwd::realpath($sys_kit);
        return ( 1, $real, undef ) if defined $real;
    }

    my $data = $ENV{XDG_DATA_HOME};
    if ( !defined $data || $data eq '' ) {
        my $home = $ENV{HOME};
        $data = "$home/.local/share" if defined $home && $home ne '';
    }
    if ( defined $data && $data ne '' && is_kit("$data/aapp-kit") ) {
        my $real = Cwd::realpath("$data/aapp-kit");
        return ( 1, $real, undef ) if defined $real;
    }

    return ( 0, undef, "no AAPP kit found for '$aapp'" );
}

# Usage     : if (AAPP::Loop::Kit::is_kit($dir)) { ... }
# Purpose   : Checks whether a directory holds a usable AAPP kit.
# Returns   : 1 if valid kit directory, 0 otherwise.
sub is_kit
{
    my ($dir) = @_;
    return 0 if !defined $dir || $dir eq '';
    return ( -f "$dir/templates/pre-commit" && -f "$dir/templates/seeds/AGENTS.md" && -r "$dir/lib/AAPP/Runner.pm" ) ? 1 : 0;
}

# Usage     : my ($ok, $base, $err) = AAPP::Loop::Kit::load_kit($explicit_path)
# Purpose   : Finds the kit, prepends its lib/ to @INC, exports AAPP_* env vars,
#             and loads AAPP::Constants.
# Returns   : (1, $base, undef) on success, or (0, undef, $error).
sub load_kit
{
    my ($explicit) = @_;
    my ( $ok, $base, $err ) = find_kit($explicit);
    return ( 0, undef, $err ) if !$ok;

    my $lib = "$base/lib";
    unshift @INC, $lib unless grep { $_ eq $lib } @INC;

    $ENV{AAPP_BASE}      = $base;
    $ENV{AAPP_LIB}       = $lib;
    $ENV{AAPP_TEMPLATES} = "$base/templates";

    eval { require AAPP::Constants; };
    if ($@) {
        return ( 0, undef, "cannot load AAPP::Constants from '$base': $@" );
    }
    return ( 1, $base, undef );
}

# Usage     : my $path = AAPP::Loop::Kit::find_in_path('aapp')
# Purpose   : Finds the first executable file with the given name on PATH.
# Returns   : The full path, or undef if not found.
sub find_in_path
{
    my ($name) = @_;
    my $path_env = $ENV{PATH} // '';
    for my $dir ( split( /:/, $path_env ) ) {
        next if !defined $dir || $dir eq '';
        my $candidate = File::Spec->catfile( $dir, $name );
        return $candidate if -f $candidate && -x $candidate;
    }
    return;
}

# Usage     : my $dir = AAPP::Loop::Kit::sys_conf_dir()
# Purpose   : Returns the system configuration directory from AAPP::Paths::sys_conf_dir() (F56).
# Returns   : Directory path (e.g. /etc/aapp, /Library/Application Support/aapp, or $ENV{AAPP_SYS_CONF_DIR}).
sub sys_conf_dir
{
    require AAPP::Paths;
    return AAPP::Paths::sys_conf_dir();
}

# Usage     : my $id = AAPP::Loop::Kit::repo_id($repo_root)
# Purpose   : Deterministic filesystem-safe slug for a repository root (<basename>-<sha8>)
#             keeping [A-Za-z0-9._-] so two clones with the same folder name never collide.
# Returns   : Slug string.
sub repo_id
{
    my ($repo_root) = @_;
    die "AAPP::Loop::Kit::repo_id: repo_root required\n" if !defined $repo_root || $repo_root eq '';
    my $real = Cwd::realpath($repo_root) // File::Spec->rel2abs($repo_root);
    $real =~ s{/+\z}{};
    $real = '/' if $real eq '';
    my $base = File::Basename::basename($real);
    $base =~ s/[^A-Za-z0-9._-]+/-/g;
    $base =~ s/^-+|-+\z//g;
    $base = 'repo' if $base eq '';
    my $hash = substr( Digest::SHA::sha256_hex($real), 0, 8 );
    return "$base-$hash";
}

1;
