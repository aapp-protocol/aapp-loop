#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use v5.26;

use File::Spec ();
use File::Temp qw(tempdir);
use Test::More;

BEGIN {
    use_ok('AAPP::Loop::Kit');
    use_ok('AAPP::Loop::Config');
}

sub write_file
{
    my ( $path, $content, $mode ) = @_;
    open( my $fh, '>:utf8', $path ) or die "write $path: $!";
    print {$fh} $content;
    close($fh);
    chmod( $mode, $path ) if defined $mode;
    return $path;
}

sub make_fake_kit
{
    my ($dir) = @_;
    mkdir($dir)                   or die "mkdir $dir: $!" unless -d $dir;
    mkdir("$dir/templates")       or die "mkdir: $!";
    mkdir("$dir/templates/seeds") or die "mkdir: $!";
    mkdir("$dir/lib")             or die "mkdir: $!";
    mkdir("$dir/lib/AAPP")        or die "mkdir: $!";
    write_file( "$dir/templates/pre-commit",       "" );
    write_file( "$dir/templates/seeds/AGENTS.md",  "" );
    write_file( "$dir/lib/AAPP/Runner.pm",         "package AAPP::Runner;\n1;\n" );
    write_file( "$dir/lib/AAPP/Constants.pm",
        "package AAPP::Constants;\nuse Exporter 'import';\nour \@EXPORT_OK = qw(RETURN_OK);\nuse constant RETURN_OK => 1;\nuse constant SYS_CONF_DIR_DEFAULT => '/etc/aapp';\n1;\n" );
    return $dir;
}

sub valid_config_text
{
    my (%over) = @_;
    my $impl   = $over{implementer} // 'antigravity:low';
    my $rev    = $over{reviewer}    // 'claude:high';
    my $mr     = $over{max_rounds}  // '2';
    my $mi     = $over{max_items}   // '5';
    my $mt     = $over{max_tries}   // '3';
    my $mrt    = $over{max_request_turns} // '3';
    my $rw     = $over{retry_wait}  // '0';
    my $mqp    = $over{min_quota_plan}  // '30';
    my $mqi    = $over{min_quota_issue} // '15';
    my $allow  = $over{allow} // "allow = aapp commit\nallow = aapp plan commit\nallow = git status\nallow = prove\n";
    my $sn     = $over{send_notes} // 'false';
    my $extra  = $over{extra} // '';
    return <<"CONF";
[roles]
implementer = $impl
reviewer    = $rev

[limits]
max_rounds        = $mr
max_items         = $mi
max_tries         = $mt
max_request_turns = $mrt
retry_wait        = $rw
min_quota_plan    = $mqp
min_quota_issue   = $mqi

[commands]
$allow

[issues]
send_notes = $sn

[vendor.antigravity]
cmd        = agy
model_low  = test-agy-low
model_high = test-agy-high

[vendor.claude]
cmd         = claude
model_low   = sonnet
effort_low  = medium
model_high  = opus
effort_high = medium
$extra
CONF
}

subtest 'Kit discovery by path and PATH' => sub {
    my $tmp = tempdir( CLEANUP => 1 );
    my $kit = make_fake_kit("$tmp/fake-kit");

    my ( $ok, $base, $err ) = AAPP::Loop::Kit::find_kit($kit);
    ok( $ok, 'find_kit finds explicit kit path' ) or diag($err);
    is( $base, $kit, 'returns kit base path' );

    my ( $ok_bad, undef, $err_bad ) = AAPP::Loop::Kit::find_kit("$tmp/nope");
    ok( !$ok_bad, 'refuses missing kit path' );
    like( $err_bad, qr/kit/i, 'error mentions kit' );

    # Via aapp on PATH
    my $bin = "$tmp/bin";
    mkdir($bin) or die "mkdir: $!";
    write_file( "$bin/aapp", "#!/usr/bin/env perl\nexit 0;\n", 0755 );
    symlink( "$kit/templates", "$bin/templates" );
    symlink( "$kit/lib",       "$bin/lib" );
    local $ENV{PATH}          = "$bin";
    local $ENV{XDG_DATA_HOME} = "$tmp/xdg";
    local $ENV{HOME}          = "$tmp/home";
    my ( $ok_p, $base_p, $err_p ) = AAPP::Loop::Kit::find_kit();
    ok( $ok_p, 'find_kit finds kit from aapp on PATH' ) or diag($err_p);
    is( $base_p, $bin, 'returns folder of aapp on PATH holding kit' );

    # Refused when not on PATH
    local $ENV{PATH} = "$tmp/empty";
    mkdir("$tmp/empty");
    my ( $ok_none, undef, $err_none ) = AAPP::Loop::Kit::find_kit();
    ok( !$ok_none, 'refuses when no kit on PATH' );
    ok( defined $err_none && length $err_none, 'gives reason' );
};

subtest 'Config valid file and repeated allow lines' => sub {
    my $tmp  = tempdir( CLEANUP => 1 );
    my $file = write_file( "$tmp/loop.conf", valid_config_text(), 0644 );

    my ( $ok, $cfg, $err ) = AAPP::Loop::Config::load( $file, explicit => 1 );
    ok( $ok, 'valid config loads' ) or diag($err);
    is( $cfg->{path}, $file, 'records config path' );
    ok( $cfg->{explicit}, 'marks explicit config' );
    is_deeply(
        $cfg->{commands}{allow},
        [ 'aapp commit', 'aapp plan commit', 'git status', 'prove' ],
        'repeated allow lines all kept in order'
    );
    is( $cfg->{roles}{implementer}{vendor}, 'antigravity', 'implementer vendor parsed' );
    is( $cfg->{roles}{implementer}{tier},   'low',         'implementer tier parsed' );
    is( $cfg->{roles}{implementer}{model},  'test-agy-low', 'implementer model resolved' );
    is( $cfg->{roles}{reviewer}{vendor},    'claude',      'reviewer vendor parsed' );
    is( $cfg->{roles}{reviewer}{tier},      'high',        'reviewer tier parsed' );
    is( $cfg->{roles}{reviewer}{model},     'opus',        'reviewer model resolved' );
    is( $cfg->{roles}{reviewer}{effort},    'medium',      'reviewer effort resolved' );
    is( $cfg->{limits}{retry_wait},         0,             'retry_wait = 0 allowed' );
    is( $cfg->{issues}{send_notes},         0,             'send_notes false => 0' );
};

subtest 'Config fail-closed errors' => sub {
    my $tmp = tempdir( CLEANUP => 1 );

    # Missing file
    my ( $ok, undef, $err ) = AAPP::Loop::Config::load( "$tmp/missing.conf", explicit => 1 );
    ok( !$ok, 'missing file refused' );
    like( $err, qr/missing\.conf/, 'error names file' );

    # Missing key
    my $no_key = valid_config_text();
    $no_key =~ s/^max_rounds.*\n//m;
    my $f_nokey = write_file( "$tmp/nokey.conf", $no_key );
    ( $ok, undef, $err ) = AAPP::Loop::Config::load( $f_nokey, explicit => 1 );
    ok( !$ok, 'missing key refused' );
    like( $err, qr/max_rounds/, 'error names missing key' );

    # Unknown key
    my $f_unk = write_file( "$tmp/unk.conf", valid_config_text( extra => "\n[limits]\nbogus = 1\n" ) );
    ( $ok, undef, $err ) = AAPP::Loop::Config::load( $f_unk, explicit => 1 );
    ok( !$ok, 'unknown key refused' );
    like( $err, qr/bogus/, 'error names unknown key' );

    # Wrong value
    my $f_bad = write_file( "$tmp/bad.conf", valid_config_text( send_notes => 'maybe' ) );
    ( $ok, undef, $err ) = AAPP::Loop::Config::load( $f_bad, explicit => 1 );
    ok( !$ok, 'invalid boolean refused' );
    like( $err, qr/send_notes/, 'error names key' );

    # Ceilings
    my $f_r = write_file( "$tmp/r3.conf", valid_config_text( max_rounds => 3 ) );
    ( $ok, undef, $err ) = AAPP::Loop::Config::load( $f_r, explicit => 1 );
    ok( !$ok, 'max_rounds > 2 refused' );
    like( $err, qr/max_rounds/, 'error names max_rounds' );

    my $f_t = write_file( "$tmp/t6.conf", valid_config_text( max_tries => 6 ) );
    ( $ok, undef, $err ) = AAPP::Loop::Config::load( $f_t, explicit => 1 );
    ok( !$ok, 'max_tries > 5 refused' );
    like( $err, qr/max_tries/, 'error names max_tries' );

    # Reviewer low with implementer high
    my $f_tier = write_file( "$tmp/tier.conf", valid_config_text( implementer => 'claude:high', reviewer => 'antigravity:low' ) );
    ( $ok, undef, $err ) = AAPP::Loop::Config::load( $f_tier, explicit => 1 );
    ok( !$ok, 'reviewer low with implementer high refused' );

    # Explicit model id is not compared
    my $f_id = write_file( "$tmp/id.conf", valid_config_text( implementer => 'claude:high', reviewer => 'antigravity:custom-model-1' ) );
    ( $ok, my $cfg_id, $err ) = AAPP::Loop::Config::load( $f_id, explicit => 1 );
    ok( $ok, 'explicit model id not compared against tier' ) or diag($err);
    is( $cfg_id->{roles}{reviewer}{model}, 'custom-model-1', 'explicit model id preserved' );

    # Default file ownership check (not root / writable by others)
    my $f_perm = write_file( "$tmp/perm.conf", valid_config_text(), 0666 );
    ( $ok, undef, $err ) = AAPP::Loop::Config::load( $f_perm, explicit => 0 );
    ok( !$ok, 'default file writable by others or non-root refused' );
    like( $err, qr/perm\.conf/, 'error names file' );

    # Forbidden allow prefixes
    for my $bad_allow ( 'aapp amend approve', 'aapp amend refuse', 'aapp amend decision', 'aapp amend', 'aapp' ) {
        my $f = write_file( "$tmp/allow.conf", valid_config_text( allow => "allow = $bad_allow\n" ) );
        ( $ok, undef, $err ) = AAPP::Loop::Config::load( $f, explicit => 1 );
        ok( !$ok, "forbidden allow '$bad_allow' refused" );
        like( $err, qr/allow/i, "error mentions allow for '$bad_allow'" );
    }
};

done_testing();
