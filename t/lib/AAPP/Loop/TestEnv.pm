package AAPP::Loop::TestEnv;

use strict;
use warnings;
use utf8;
use v5.26;

use File::Spec ();
use File::Temp qw(tempdir);

# Usage     : my $env = AAPP::Loop::TestEnv->new()
# Purpose   : Isolates tests from host config and state directories by redirecting
#             AAPP_SYS_CONF_DIR, XDG_STATE_HOME, XDG_DATA_HOME, and HOME into a
#             throwaway tempdir, restoring %ENV when the guard goes out of scope.
# Returns   : Blessed guard object.
sub new
{
    my ($class) = @_;
    my $root = tempdir( CLEANUP => 1 );
    my %saved;
    for my $k (qw(AAPP_SYS_CONF_DIR XDG_STATE_HOME XDG_DATA_HOME HOME)) {
        $saved{$k} = exists $ENV{$k} ? $ENV{$k} : undef;
    }

    my $sys   = File::Spec->catdir( $root, 'etc-aapp' );
    my $state = File::Spec->catdir( $root, 'xdg-state' );
    my $data  = File::Spec->catdir( $root, 'xdg-data' );
    my $home  = File::Spec->catdir( $root, 'home' );
    mkdir($_) for ( $sys, $state, $data, $home );

    # Preserve read-only discovery of the installed aapp-kit so `aapp init` works in isolated tests.
    my $real_data = $ENV{XDG_DATA_HOME};
    if ( ( !defined $real_data || $real_data eq '' ) && defined $ENV{HOME} && $ENV{HOME} ne '' ) {
        $real_data = File::Spec->catdir( $ENV{HOME}, '.local', 'share' );
    }
    if ( defined $real_data && -d "$real_data/aapp-kit" ) {
        symlink( "$real_data/aapp-kit", "$data/aapp-kit" );
    }

    $ENV{AAPP_SYS_CONF_DIR} = $sys;
    $ENV{XDG_STATE_HOME}    = $state;
    $ENV{XDG_DATA_HOME}     = $data;
    $ENV{HOME}              = $home;

    return bless {
        root  => $root,
        sys   => $sys,
        state => $state,
        data  => $data,
        home  => $home,
        saved => \%saved,
    }, $class;
}

sub sys_dir   { return $_[0]->{sys}; }
sub state_dir { return $_[0]->{state}; }
sub data_dir  { return $_[0]->{data}; }
sub home_dir  { return $_[0]->{home}; }

sub DESTROY
{
    my ($self) = @_;
    for my $k ( keys %{ $self->{saved} } ) {
        if ( defined $self->{saved}{$k} ) {
            $ENV{$k} = $self->{saved}{$k};
        }
        else {
            delete $ENV{$k};
        }
    }
}

1;
