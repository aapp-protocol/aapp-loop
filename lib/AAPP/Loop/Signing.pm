package AAPP::Loop::Signing;

use strict;
use warnings;
use utf8;
use v5.26;

use Cwd        ();
use File::Spec ();

use AAPP::Loop::Runner ();

# Usage     : my ($ok, $env, $err) = AAPP::Loop::Signing::prepare(repo => $repo, config => \%signing, libexec => $dir)
# Purpose   : When commit.gpgsign is on in the repository, validates [signing] config and builds
#             the GIT_CONFIG_COUNT environment so every git command signs with the loop's own key.
# Returns   : (1, \%env, undef) on success, or (0, undef, $error).
sub prepare
{
    my (%opt) = @_;
    my $repo    = $opt{repo}    or return ( 0, undef, 'repo path required' );
    my $scfg    = $opt{config}  // {};
    my $libexec = $opt{libexec} // '';

    # Use kit's AAPP::Signing::will_sign so yes/on/1/true are all honored (F54, F56).
    require AAPP::Signing;
    require AAPP::Constants;
    my ( $rc, $will ) = AAPP::Signing::will_sign($repo);
    if ( !defined $rc || $rc != AAPP::Constants::RETURN_OK() || ref $will ne 'HASH' ) {
        return ( 0, undef, 'failed to determine commit.gpgsign setting: ' . ( defined $will ? $will : 'unknown error' ) );
    }
    if ( !$will->{sign} ) {
        return ( 1, {}, undef );
    }

    my $format = $scfg->{format} // '';
    my $key    = $scfg->{key}    // '';
    if ( $format ne 'ssh' && $format ne 'openpgp' ) {
        return ( 0, undef, "repository has commit.gpgsign=true; [signing] with format=ssh|openpgp and key is required" );
    }
    if ( $key eq '' ) {
        return ( 0, undef, "repository has commit.gpgsign=true; [signing].key is required" );
    }

    if ( $format eq 'ssh' ) {
        my $real_key  = Cwd::realpath($key);
        my $real_repo = Cwd::realpath($repo);
        if ( !defined $real_key || !-f $real_key ) {
            return ( 0, undef, "signing ssh key '$key' does not exist" );
        }
        if ( defined $real_repo && ( $real_key eq $real_repo || index( $real_key, "$real_repo/" ) == 0 ) ) {
            return ( 0, undef, "signing ssh key '$key' must not live inside the repository" );
        }
        my @st = stat($real_key);
        return ( 0, undef, "cannot stat signing ssh key '$key': $!" ) unless @st;
        if ( $st[2] & 0077 ) {
            return ( 0, undef, "signing ssh key '$key' must not be readable by group or others (chmod 600)" );
        }
        $key = $real_key;
    }

    my $gpg_sign    = File::Spec->catfile( $libexec, 'gpg-sign' );
    my $passphrase  = File::Spec->catfile( $libexec, 'passphrase' );

    my @entries = (
        [ 'user.signingkey', $key ],
        [ 'gpg.format',      $format ],
        [ 'commit.gpgsign',  'true' ],
    );
    if ( $format eq 'openpgp' ) {
        push @entries, [ 'gpg.program', $gpg_sign ];
    }

    my %env = (
        GIT_CONFIG_COUNT => scalar(@entries),
    );
    for my $i ( 0 .. $#entries ) {
        $env{"GIT_CONFIG_KEY_$i"}   = $entries[$i][0];
        $env{"GIT_CONFIG_VALUE_$i"} = $entries[$i][1];
    }

    if ( defined $scfg->{passphrase_cmd} && $scfg->{passphrase_cmd} ne '' ) {
        $env{AAPP_LOOP_PASSPHRASE_CMD} = $scfg->{passphrase_cmd};
        $env{AAPP_LOOP_PASSPHRASE_BIN} = $passphrase;
    }
    else {
        $env{AAPP_LOOP_PASSPHRASE_CMD} = undef;
        $env{AAPP_LOOP_PASSPHRASE_BIN} = undef;
    }
    if ( $format eq 'ssh' ) {
        $env{SSH_ASKPASS}         = $passphrase;
        $env{SSH_ASKPASS_REQUIRE} = 'force';
        $env{DISPLAY}             = $ENV{DISPLAY} // ':0';
        # Always clear SSH_AUTH_SOCK so an unlocked user agent cannot mask a broken passphrase_cmd.
        $env{SSH_AUTH_SOCK}       = undef;
    }

    return ( 1, \%env, undef );
}

# Usage     : my ($ok, $err) = AAPP::Loop::Signing::test_signature(repo => $repo, env => \%env)
# Purpose   : Runs `git commit-tree -S` on HEAD's tree without modifying HEAD or writing refs.
# Returns   : (1, undef) if signing succeeds, or (0, $error).
sub test_signature
{
    my (%opt) = @_;
    my $repo = $opt{repo} or return ( 0, 'repo path required' );
    my $env  = $opt{env}  // {};

    return ( 1, undef ) if !keys %$env;

    my $res = AAPP::Loop::Runner::run(
        cmd   => [ 'git', 'commit-tree', '-S', 'HEAD^{tree}' ],
        cwd   => $repo,
        env   => $env,
        stdin => "aapp-loop signing probe\n",
    );
    if ( $res->{exit_code} != 0 ) {
        my $msg = $res->{stderr} // '';
        $msg =~ s/^\s+|\s+$//g;
        $msg = 'signing failed' if $msg eq '';
        return ( 0, "test signature failed: $msg" );
    }
    return ( 1, undef );
}

1;
