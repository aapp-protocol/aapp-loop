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

    # Empty [logs].dir refused
    my $f_log = write_file( "$tmp/log.conf", valid_config_text( extra => "\n[logs]\ndir =\n" ) );
    ( $ok, undef, $err ) = AAPP::Loop::Config::load( $f_log, explicit => 1 );
    ok( !$ok, 'empty logs.dir refused' );
    like( $err, qr/logs\.dir/, 'error names logs.dir' );
};

subtest 'repo_id determinism, 3-tier merge, allow_extra, and config doc template sync' => sub {
    my $tmp = tempdir( CLEANUP => 1 );
    my $r1  = "$tmp/a/my-repo";
    my $r2  = "$tmp/b/my-repo";
    mkdir("$tmp/a") or die;
    mkdir("$tmp/b") or die;
    mkdir($r1) or die;
    mkdir($r2) or die;

    my $id1 = AAPP::Loop::Kit::repo_id($r1);
    my $id2 = AAPP::Loop::Kit::repo_id($r2);
    like( $id1, qr/^my-repo-[0-9a-f]{8}$/, 'repo_id has sanitized basename and 8-hex hash' );
    is( $id1, AAPP::Loop::Kit::repo_id($r1), 'repo_id is deterministic' );
    isnt( $id1, $id2, 'two clones with same basename produce distinct repo_ids' );

    my $r_dot = "$tmp/My.Repo";
    mkdir($r_dot) or die;
    like( AAPP::Loop::Kit::repo_id($r_dot), qr/^My\.Repo-[0-9a-f]{8}$/, 'repo_id preserves [A-Za-z0-9._-]' );

    # Direct 3-tier merge test (central -> per-repo -> cli) without weakening production ownership checks
    my $central = write_file( "$tmp/central.conf", valid_config_text(
        max_items => 5,
        retry_wait => 60,
        allow => "allow = aapp commit\nallow = git status\nallow = prove\n",
    ) );
    my $per_repo = write_file( "$tmp/per-repo.conf", <<"CONF" );
[limits]
max_items = 2

[commands]
allow = aapp commit
allow = git status
allow_extra = make test

[logs]
dir = $tmp/custom-logs
CONF
    my $cli = write_file( "$tmp/cli.conf", <<"CONF" );
[limits]
retry_wait = 0

[commands]
allow_extra = perl -c
CONF
    my ( $mok, $mcfg, $merr ) = AAPP::Loop::Config::_load_layers(
        [
            { name => 'central',  path => $central,  check_owner => 0, required => 0 },
            { name => 'per-repo', path => $per_repo, check_owner => 0, required => 0 },
            { name => 'cli',      path => $cli,      check_owner => 0, required => 1 },
        ],
        explicit => 1,
    );
    ok( $mok, '3-tier merge succeeds' ) or diag($merr);
    is( $mcfg->{limits}{max_items},  2,  'per-repo overrides central scalar key' );
    is( $mcfg->{limits}{retry_wait}, 0,  'cli overrides central scalar key' );
    is( $mcfg->{limits}{max_rounds}, 2,  'central default preserved through partial overrides' );
    is_deeply(
        $mcfg->{commands}{allow},
        [ 'aapp commit', 'git status', 'make test', 'perl -c' ],
        'per-repo allow replaces central; per-repo and cli allow_extra append in order'
    );
    is( $mcfg->{logs}{dir}, "$tmp/custom-logs", 'logs.dir preserved from per-repo layer' );
    is_deeply( $mcfg->{sources}, [ $central, $per_repo, $cli ], 'sources records all 3 layers in order' );
    is( $mcfg->{origin}{'limits.max_rounds'}, $central,  'origin for max_rounds is central' );
    is( $mcfg->{origin}{'limits.max_items'},  $per_repo, 'origin for max_items is per-repo' );
    is( $mcfg->{origin}{'limits.retry_wait'}, $cli,      'origin for retry_wait is cli' );
    is( $mcfg->{origin}{'commands.allow'},    $per_repo, 'origin for commands.allow is per-repo' );
    is( $mcfg->{origin}{'commands.allow_extra'}, $cli,   'origin for commands.allow_extra is cli' );

    # Per-layer forbidden allow rejected even when a higher layer replaces allow
    my $bad_central = write_file( "$tmp/bad-central.conf", valid_config_text(
        allow => "allow = aapp amend approve\n",
    ) );
    my ( $fb_ok, undef, $fb_err ) = AAPP::Loop::Config::_load_layers(
        [
            { name => 'central',  path => $bad_central, check_owner => 0, required => 0 },
            { name => 'per-repo', path => $per_repo,    check_owner => 0, required => 0 },
        ],
        explicit => 1,
    );
    ok( !$fb_ok, 'forbidden allow in lower layer rejected even if higher layer replaces allow' );
    like( $fb_err, qr/bad-central\.conf.*allow/, 'error names offending lower layer file' );

    my $cfg = $mcfg;
    my $ok;
    my $err;

    # Forbidden allow_extra rejected immediately
    my $bad_extra = write_file( "$tmp/bad-extra.conf", valid_config_text(
        extra => "\n[commands]\nallow_extra = aapp amend approve\n",
    ) );
    ( $ok, undef, $err ) = AAPP::Loop::Config::load( $bad_extra, explicit => 1 );
    ok( !$ok, 'forbidden allow_extra refused' );
    like( $err, qr/allow_extra/, 'error mentions allow_extra' );

    # Non-root central file fails ownership check
    my $sys_dir = $TEST_ENV->sys_dir();
    write_file( "$sys_dir/loop.conf", valid_config_text(), 0644 );
    if ( $> != 0 ) {
        my ( $sok, undef, $serr ) = AAPP::Loop::Config::load( undef, repo => $r1, explicit => 0 );
        ok( !$sok, 'non-root central config refused' );
        like( $serr, qr/owned by root/, 'error mentions root ownership' );
    }
    unlink("$sys_dir/loop.conf");

    # propose() without existing config uses template and preserves [logs] with existing config
    my $proposed_new = AAPP::Loop::Config::propose( undef, { antigravity => ['agy-1'], claude => { sonnet => 'sonnet' } } );
    like( $proposed_new, qr/model_low\s*=\s*agy-1/, 'propose fills starter template model_low' );
    my $proposed_keep = AAPP::Loop::Config::propose( $cfg, { antigravity => ['test-agy-low'], claude => { sonnet => 'sonnet' } } );
    like( $proposed_keep, qr{\[logs\]\ndir = \Q$tmp/custom-logs\E}, 'propose preserves [logs].dir' );

    # docs/reference/configuration.md ini example matches templates/loop/loop.conf.example verbatim and passes Config::load
    my $tpl_path = AAPP::Loop::Config::template_path();
    open( my $tfh, '<:utf8', $tpl_path ) or die "read $tpl_path: $!";
    my $tpl_text = do { local $/; <$tfh> };
    close($tfh);
    my ( $tok, $tcfg, $terr ) = AAPP::Loop::Config::load( $tpl_path, explicit => 1 );
    ok( $tok, 'templates/loop/loop.conf.example passes Config::load' ) or diag($terr);

    my $cfg_doc = 'docs/reference/configuration.md';
    open( my $rfh, '<:utf8', $cfg_doc ) or die "read $cfg_doc: $!";
    my $doc_text = do { local $/; <$rfh> };
    close($rfh);
    my ($ini_block) = $doc_text =~ /```ini\r?\n(.*?)\r?\n```/s;
    my $norm_tpl = $tpl_text =~ s/\s+\z//r;
    my $norm_ini = ( $ini_block // '' ) =~ s/\s+\z//r;
    is( $norm_ini, $norm_tpl, 'configuration.md ini example matches templates/loop/loop.conf.example verbatim' );

    # [isolation] validation and propose() preservation
    my $f_iso_ok = write_file( "$tmp/iso-ok.conf", valid_config_text(
        extra => "\n[isolation]\nagent_user = aapp-agent\nagent_group = aapp-loop\nmax_signs_per_turn = 12\n",
    ) );
    my ( $iok, $icfg, $ierr ) = AAPP::Loop::Config::load( $f_iso_ok, explicit => 1 );
    ok( $iok, 'valid [isolation] loads' ) or diag($ierr);
    is( $icfg->{isolation}{agent_user}, 'aapp-agent', 'agent_user parsed' );
    is( $icfg->{isolation}{agent_group}, 'aapp-loop', 'agent_group parsed' );
    is( $icfg->{isolation}{max_signs_per_turn}, 12, 'max_signs_per_turn parsed' );
    my $prop_iso = AAPP::Loop::Config::propose( $icfg, { antigravity => ['test-agy-low'], claude => { sonnet => 'sonnet' } } );
    like( $prop_iso, qr{\[isolation\]\nagent_user = aapp-agent}, 'propose preserves [isolation]' );

    my $f_iso_root = write_file( "$tmp/iso-root.conf", valid_config_text( extra => "\n[isolation]\nagent_user = root\n" ) );
    my ( $ir_ok, undef, $ir_err ) = AAPP::Loop::Config::load( $f_iso_root, explicit => 1 );
    ok( !$ir_ok, 'isolation agent_user = root refused' );
    like( $ir_err, qr/root/, 'error mentions root' );

    my $f_iso_empty = write_file( "$tmp/iso-empty.conf", valid_config_text( extra => "\n[isolation]\nagent_group = aapp-loop\n" ) );
    my ( $ie_ok ) = AAPP::Loop::Config::load( $f_iso_empty, explicit => 1 );
    ok( !$ie_ok, 'isolation missing agent_user refused' );
};

done_testing();
