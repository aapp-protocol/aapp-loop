#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use v5.26;

use Cwd        ();
use File::Spec ();
use File::Temp qw(tempdir);
use lib        't/lib';
use AAPP::Loop::TestEnv ();
use Test::More;

BEGIN {
    use_ok('AAPP::Loop::Kit');
    use_ok('AAPP::Loop::Config');
    AAPP::Loop::Kit::load_kit();
}

my $TEST_ENV = AAPP::Loop::TestEnv->new();

my $ROOT   = Cwd::realpath( File::Spec->catdir( File::Spec->rel2abs(__FILE__), '..', '..' ) );
my $SCRIPT = File::Spec->catfile( $ROOT, 'scripts', 'live-trial' );

require $SCRIPT;

subtest 'Argument parsing' => sub {
    my ( $ok, $o, $err ) = parse_args( 'setup', 'dir', '/tmp/x', 'scenario', 'amend', 'impl', 'claude:sonnet', 'rev', 'antigravity:test' );
    ok( $ok, 'parses setup args' ) or diag($err);
    is( $o->{scenario}, 'amend', 'scenario parsed' );
    is( $o->{impl}, 'claude:sonnet', 'impl parsed' );

    my ( $rok, $ro ) = parse_args( 'run', 'mode', 'plans', 'rereview' );
    ok( $rok && $ro->{mode} eq 'plans' && $ro->{rereview}, 'parses run mode and rereview' );

    my ($bad) = parse_args( 'setup', 'scenario', 'nope' );
    ok( !$bad, 'rejects invalid scenario' );
};

subtest 'setup amend scenario and marker-guarded clean' => sub {
    my $tmp   = tempdir( CLEANUP => 1 );
    my $trial = File::Spec->catdir( $tmp, 'trial' );
    my $plain = File::Spec->catdir( $tmp, 'not-a-trial' );
    mkdir($plain) or die;

    eval { do_clean( { dir => $plain } ) };
    like( $@, qr/missing \.aapp-loop-trial/, 'clean refuses directory without marker' );
    ok( -d $plain, 'non-trial directory left untouched' );

    my $rc = do_setup( {
        dir      => $trial,
        scenario => 'amend',
        impl     => 'claude:sonnet',
        rev      => 'antigravity:demo-model',
    } );
    is( $rc, 0, 'setup amend succeeds' );

    my $key  = File::Spec->catfile( $trial, 'loop_ed25519' );
    my $conf = File::Spec->catfile( $trial, 'loop.conf' );
    my $repo = File::Spec->catfile( $trial, 'repo' );
    ok( -f File::Spec->catfile( $trial, '.aapp-loop-trial' ), 'marker file written' );
    ok( -f $key, 'SSH signing key created' );
    my @st = stat($key);
    is( $st[2] & 0077, 0, 'SSH signing key is chmod 600' );
    ok( -f File::Spec->catfile( $repo, 'fmt.pl' ), 'fmt.pl fixture created for amend scenario' );

    my ( $cok, $cfg, $cerr ) = AAPP::Loop::Config::load( $conf, explicit => 1 );
    ok( $cok, 'generated loop.conf passes AAPP::Loop::Config::load' ) or diag($cerr);
    is( $cfg->{signing}{format}, 'ssh', 'signing format is ssh' );
    is( $cfg->{logs}{dir}, File::Spec->catdir( $trial, 'logs' ), 'generated loop.conf sets [logs].dir inside trial dir' );

    open( my $pfh, '<:utf8', File::Spec->catfile( $repo, '.plans', 'current', 'P1-shout-suffix.md' ) ) or die;
    my $plan = do { local $/; <$pfh> };
    close($pfh);
    unlike( $plan, qr/^- \[ \] `fmt\.pl`/m, 'fmt.pl intentionally omitted from Target Files' );

    is( do_clean( { dir => $trial } ), 0, 'clean removes marked trial directory' );
    ok( !-e $trial, 'trial directory removed' );
};

done_testing();
