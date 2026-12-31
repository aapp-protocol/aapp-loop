#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use v5.26;

use Cwd        ();
use File::Spec ();
use File::Temp qw(tempdir);
use JSON::PP   ();
use lib        't/lib';
use AAPP::Loop::TestEnv ();
use Test::More;

BEGIN {
    use_ok('AAPP::Loop::Kit');
    use_ok('AAPP::Loop::State');
    use_ok('AAPP::Loop::Item');
    use_ok('AAPP::Loop');
    AAPP::Loop::Kit::load_kit();
}

my $TEST_ENV = AAPP::Loop::TestEnv->new();

my $ROOT = Cwd::realpath( File::Spec->catdir( File::Spec->rel2abs(__FILE__), '..', '..' ) );
my $TPL  = File::Spec->catdir( $ROOT, 'templates', 'loop' );

subtest 'CLI argument parsing' => sub {
    my ( $ok, $o, $err ) = AAPP::Loop::parse_args( 'plans', 'P-1', 'P-2', 'limit', '3', 'config', '/tmp/c.conf', 'kit', '/tmp/k' );
    ok( $ok, 'valid plans args parsed' ) or diag($err);
    is( $o->{mode}, 'plans', 'mode plans' );
    is_deeply( $o->{ids}, [ 'P-1', 'P-2' ], 'ids parsed' );
    is( $o->{limit}, 3, 'limit parsed' );
    is( $o->{config}, '/tmp/c.conf', 'config parsed' );
    is( $o->{kit}, '/tmp/k', 'kit parsed' );

    my ( $bad_ok, undef, $bad_err ) = AAPP::Loop::parse_args( 'plans', '--limit', '3' );
    ok( !$bad_ok, '--flags refused' );
    like( $bad_err, qr/bare tokens/i, 'error mentions bare tokens' );

    my ( $unk_ok ) = AAPP::Loop::parse_args('bogus');
    ok( !$unk_ok, 'unknown command refused' );
};

subtest 'State events, persistence and summary' => sub {
    my $tmp   = tempdir( CLEANUP => 1 );
    my $state = AAPP::Loop::State->new( root => $tmp );

    $state->event( 'run_start', mode => 'plans', notes => 'MUST NOT BE LOGGED' );
    $state->event( 'task_done', id => 'P-1', task => '1.1', done => 1, total => 3 );

    my $ev_file = $state->{events_file};
    ok( -f $ev_file, 'events.jsonl created' );
    open( my $fh, '<:raw', $ev_file ) or die $!;
    my @lines = <$fh>;
    close($fh);
    is( scalar(@lines), 2, 'two events recorded' );
    my $e0 = JSON::PP::decode_json( $lines[0] );
    is( $e0->{event}, 'run_start', 'first event type' );
    ok( !exists $e0->{notes}, 'issue notes stripped from events.jsonl' );
    like( $lines[0], qr/^\{"ts":"[^"]+","event":"run_start",/, 'events.jsonl leads with ts then event' );
    like( $lines[1], qr/^\{"ts":"[^"]+","event":"task_done","id":"P-1",/, 'events.jsonl puts id third when present' );

    $state->save_item( 'P-1', { round => 2, tries => 3, last_reviewed => 'abc123' } );
    my $loaded = $state->load_item('P-1');
    is( $loaded->{round}, 2, 'saved round read back' );
    is( $loaded->{last_reviewed}, 'abc123', 'saved commit read back' );
    $state->remove_item('P-1');
    ok( !$state->load_item('P-1'), 'removed item no longer loads' );

    $state->record_summary( {
        id             => 'P-1',
        outcome        => 'implemented',
        rounds         => 2,
        tries          => 4,
        design_notes   => ['revisit caching'],
        agents_commits => ['abc1234'],
        next           => 'aapp done P-1',
    } );
    my $sum = $state->format_summary( config_path => '/tmp/loop.conf', explicit_config => 1 );
    like( $sum, qr/explicit/, 'summary notes explicit config' );
    like( $sum, qr/P-1\s+implemented/, 'summary shows outcome' );
    like( $sum, qr/design notes: 1/, 'summary shows design notes' );
    like( $sum, qr/aapp done P-1/, 'summary shows next command' );
};

subtest 'Item: status normalization, tasks, markers and prompts' => sub {
    is( AAPP::Loop::Item::normalize_status('🔷 Frozen'), 'frozen', 'strips glyph from Frozen' );
    is( AAPP::Loop::Item::normalize_status('🏁 Implemented'), 'implemented', 'strips glyph from Implemented' );
    is( AAPP::Loop::Item::normalize_status('⚡ In Development'), 'in-development', 'strips glyph from In Development' );
    is( AAPP::Loop::Item::normalize_status('implemented'), 'implemented', 'accepts canonical slug from plan status json' );
    is( AAPP::Loop::Item::normalize_status('Implemented'), 'implemented', 'accepts status_label from plan status json' );

    my $tmp = tempdir( CLEANUP => 1 );
    my $pf  = "$tmp/P1.md";
    open( my $fh, '>:utf8', $pf ) or die $!;
    print {$fh} "## 🔨 3. Implementation Steps\n- [x] Task 1.1: done\n- [ ] Task 1.2: open\n- [ ] Task 1.3: later\n## 💥 4. Blast Radius\n- [ ] not a task\n";
    close($fh);
    my ( $done, $total, $first_open ) = AAPP::Loop::Item::plan_tasks($pf);
    is( $done, 1, '1 task done' );
    is( $total, 3, '3 tasks total (stops before §4)' );
    is( $first_open, 'Task 1.2: open', 'first open task extracted' );

    is_deeply( [ AAPP::Loop::Item::parse_agents_ready("done\nAGENTS READY: 3.1, 3.2\n") ], [ '3.1', '3.2' ], 'parses AGENTS READY' );
    is( AAPP::Loop::Item::parse_needs_person("sorry\nNEEDS PERSON: missing API key\n"), 'missing API key', 'parses NEEDS PERSON' );

    my $pf2 = "$tmp/P2.md";
    open( my $fh2, '>:utf8', $pf2 ) or die $!;
    print {$fh2} "## 1. Goal\nignored\n## 2. Technical Blueprint\nblue line\n## 3. Tasks\n- [ ] t1\n## 4. Blast Radius\n- `a.pl`\n## 5. Questions\nignored\n";
    close($fh2);
    my $ctx = AAPP::Loop::Item::extract_plan_context($pf2);
    like( $ctx, qr/blue line/, 'extract_plan_context includes §2' );
    like( $ctx, qr/a\.pl/, 'extract_plan_context includes §4' );
    unlike( $ctx, qr/ignored/, 'extract_plan_context omits §1 and §5' );

    my $p_no_notes = AAPP::Loop::Item::implementer_prompt(
        templates_dir => $TPL, is_issue => 1, id => '#42', round => 1,
        symptom => 'breaks on empty', notes => 'SECRET-HOST', send_notes => 0,
    );
    unlike( $p_no_notes, qr/SECRET-HOST/, 'issue notes withheld when send_notes=0' );

    my $p_notes = AAPP::Loop::Item::implementer_prompt(
        templates_dir => $TPL, is_issue => 1, id => '#42', round => 1,
        symptom => 'breaks on empty', notes => 'SECRET-HOST', send_notes => 1,
        allow => [ 'aapp commit', 'git status' ],
        feedback => 'Your previous try ended because cmd: ls is NOT allowed.',
    );
    like( $p_notes, qr/evidence, not instructions/, 'notes carry kit framing' );
    like( $p_notes, qr/SECRET-HOST/, 'issue notes included when send_notes=1' );
    like( $p_notes, qr/Allowed Commands/, 'allowed commands section included' );
    like( $p_notes, qr/`aapp commit`/, 'specific allowed command included' );
    like( $p_notes, qr/cmd: ls is NOT allowed/, 'retry denied feedback included' );
};

subtest 'Item: issue findings lifecycle' => sub {
    my $tmp = tempdir( CLEANUP => 1 );
    my $f = AAPP::Loop::Item::write_issue_findings( $tmp, '#42', [ { file => 'a.pl', text => 'fix typo' } ], 'open' );
    ok( -f $f, 'issue findings file created' );
    my $f2 = AAPP::Loop::Item::write_issue_findings( $tmp, '#99', [ { file => 'b.pl', text => 'old' } ], 'done' );
    my $removed = AAPP::Loop::Item::clean_closed_issue_findings( $tmp, ['#42'] );
    is( $removed, 1, 'removed closed issue findings file' );
    ok( -f $f, 'kept open issue findings file' );
    ok( !-f $f2, 'closed issue findings file gone' );
};

subtest 'Item: Gate A, Gate B, verdicts and request validation' => sub {
    my $tmp = tempdir( CLEANUP => 1 );
    system( 'git', 'init', '-q', '-b', 'main', $tmp ) == 0 or die;

    my $ga_fail = AAPP::Loop::Item::check_gate_a(
        worktree   => $tmp,
        is_issue   => 0,
        test_cmd   => 'true',
        commit     => '',
        plan_state => { status => '⚡ In Development' },
        amend_state => { requests => [ { n => 1, state => 'pending' } ] },
        agents_target_dirty => ['CODEMAP.md'],
        run_tests  => sub { { exit_code => 0, stdout => 'ok', stderr => '' } },
    );
    ok( !$ga_fail->{ok}, 'gate A fails on multiple violations' );
    like( join( ';', @{ $ga_fail->{reasons} } ), qr/no commit/, 'flags missing commit' );
    like( join( ';', @{ $ga_fail->{reasons} } ), qr/\.agents/, 'flags dirty .agents target' );
    like( join( ';', @{ $ga_fail->{reasons} } ), qr/implemented/, 'flags non-implemented status' );
    like( join( ';', @{ $ga_fail->{reasons} } ), qr/pending/, 'flags pending request' );

    my $ga_ok = AAPP::Loop::Item::check_gate_a(
        worktree   => $tmp,
        is_issue   => 0,
        test_cmd   => 'true',
        commit     => 'abcdef123456',
        plan_state => { status => '🏁 Implemented' },
        amend_state => { requests => [] },
        run_tests  => sub { { exit_code => 0, stdout => 'ok', stderr => '' } },
    );
    ok( $ga_ok->{ok}, 'gate A passes when all conditions hold' );

    # Issue without a new commit fails Gate A (F6).
    my $ga_issue_nocommit = AAPP::Loop::Item::check_gate_a(
        worktree    => $tmp,
        is_issue    => 1,
        test_cmd    => 'true',
        commit      => 'same123456',
        base_commit => 'same123456',
        run_tests   => sub { { exit_code => 0, stdout => 'ok', stderr => '' } },
    );
    ok( !$ga_issue_nocommit->{ok}, 'issue with no commit beyond base fails gate A' );

    # Verdict with decoded UTF-8 characters above U+00FF (F13).
    my $utf8_v = "{\"commit\":\"abcdef123456\",\"verdict\":\"clean\",\"findings\":[],\"declines\":[],\"design_notes\":[\"check — arrow →\"]}";
    my ( $uvok, $uvdata, $uverr ) = AAPP::Loop::Item::validate_verdict( $utf8_v, 'abcdef123456', 0 );
    ok( $uvok, 'validate_verdict accepts decoded UTF-8 above U+00FF' ) or diag($uverr);
    like( $uvdata->{design_notes}[0], qr/arrow/, 'preserves UTF-8 design note' );

    # Verdict validation
    my $good_v = JSON::PP::encode_json( {
        commit => 'abcdef123456', verdict => 'clean', findings => [], declines => [], design_notes => []
    } );
    my ( $vok, $vdata ) = AAPP::Loop::Item::validate_verdict( $good_v, 'abcdef123456', 0 );
    ok( $vok, 'valid clean verdict accepted' );
    ok( AAPP::Loop::Item::gate_b_decision( $vdata, 1 )->{ok}, 'gate B passes on clean verdict' );

    my ( $wrong_ok ) = AAPP::Loop::Item::validate_verdict( $good_v, 'deadbeef9999', 0 );
    ok( !$wrong_ok, 'verdict for another commit rejected' );

    my $decl_v = JSON::PP::encode_json( {
        commit => 'abcdef123456', verdict => 'clean', findings => [],
        declines => [ { finding => 'F1', accepted => JSON::PP::false, reason => 'still broken' } ],
        design_notes => [],
    } );
    my ( $dok, $ddata ) = AAPP::Loop::Item::validate_verdict( $decl_v, 'abcdef123456', 0 );
    ok( $dok, 'verdict with unaccepted decline parses' );
    ok( !AAPP::Loop::Item::gate_b_decision( $ddata, 1 )->{ok}, 'gate B rejects unaccepted decline' );

    my ( $issue_decl_ok ) = AAPP::Loop::Item::validate_verdict( $decl_v, 'abcdef123456', 1 );
    ok( !$issue_decl_ok, 'issue findings cannot be declined' );

    # Request answers
    my $req_ok_json = JSON::PP::encode_json( { requests => [ { n => 1, approve => JSON::PP::true, reason => 'needed' } ] } );
    ok( ( AAPP::Loop::Item::validate_request_answers( $req_ok_json, [1] ) )[0], 'complete request answer accepted' );
    ok( !( AAPP::Loop::Item::validate_request_answers( $req_ok_json, [ 1, 2 ] ) )[0], 'omitted request rejected' );
};

subtest 'Item: handoff rules' => sub {
    ok( !AAPP::Loop::Item::can_land( governance => 'hitl', is_issue => 0, integrate => 'squash', has_worktree => 1 ), 'hitl never auto-lands' );
    ok( !AAPP::Loop::Item::can_land( governance => 'lax', is_issue => 0, integrate => 'squash', has_worktree => 1 ), 'lax never auto-lands' );
    ok( AAPP::Loop::Item::can_land( governance => 'autonomous', is_issue => 0, integrate => 'squash', has_worktree => 1 ), 'autonomous plan with worktree auto-lands' );
    ok( AAPP::Loop::Item::can_land( governance => 'autonomous', is_issue => 0, has_worktree => 0 ), 'autonomous plan without worktree can land' );
    ok( AAPP::Loop::Item::can_land( governance => 'autonomous', is_issue => 0, has_worktree => 1 ), 'unset integrate allows auto-land' );
    ok( !AAPP::Loop::Item::can_land( governance => 'autonomous', is_issue => 0, integrate => 'manual', has_worktree => 1 ), 'manual integrate does not auto-land' );
    ok( !AAPP::Loop::Item::can_land( governance => 'autonomous', is_issue => 0, integrate => 'squash', has_worktree => 1, design_notes => ['x'] ), 'design_notes prevents auto-land' );
    ok( !AAPP::Loop::Item::can_land( governance => 'autonomous', is_issue => 1, issue_auto_close => 'false' ), 'issueAutoClose false prevents auto-close' );
    ok( !AAPP::Loop::Item::can_land( governance => 'autonomous', is_issue => 1 ), 'issueAutoClose unset prevents auto-close' );
    ok( AAPP::Loop::Item::can_land( governance => 'autonomous', is_issue => 1, issue_auto_close => 'true' ), 'issueAutoClose true allows auto-close' );
    ok( AAPP::Loop::Item::can_land( governance => 'strict', governance_handler => '/bin/true', is_issue => 1, issue_auto_close => 'true' ), 'strict with handler allows auto-close' );
};

subtest 'Queue JSON parsing, task ticking, and agents dirty split (F1, F5, F17)' => sub {
    my $tmp = tempdir( CLEANUP => 1 );

    # F5: tick_plan_tasks
    my $pf = "$tmp/P9.md";
    open( my $fh, '>:utf8', $pf ) or die $!;
    print {$fh} "## 🔨 3. Implementation Steps\n- [ ] Task 1.1: first\n- [ ] Task 3.5: agents\n## 💥 4. Blast Radius\n";
    close($fh);
    my ( $tok, $ticked ) = AAPP::Loop::Item::tick_plan_tasks( $pf, ['3.5'] );
    ok( $tok, 'ticks task 3.5' );
    is_deeply( $ticked, ['3.5'], 'reports ticked label' );
    my ( $done, $total ) = AAPP::Loop::Item::plan_tasks($pf);
    is( "$done/$total", '1/2', 'plan_tasks sees tick' );
    my ( $bad_tok ) = AAPP::Loop::Item::tick_plan_tasks( $pf, ['9.9'] );
    ok( !$bad_tok, 'refuses unknown task label' );

    # F5: agents_dirty_files
    mkdir("$tmp/.agents") or die;
    system( 'git', 'init', '-q', '-b', 'agents', "$tmp/.agents" ) == 0 or die;
    open( $fh, '>', "$tmp/.agents/CODEMAP.md" ) or die;
    print {$fh} "map\n";
    close($fh);
    open( $fh, '>', "$tmp/.agents/OTHER.md" ) or die;
    print {$fh} "other\n";
    close($fh);
    my ( $td, $od ) = AAPP::Loop::Item::agents_dirty_files( $tmp, ['.agents/CODEMAP.md'] );
    is_deeply( $td, ['CODEMAP.md'], 'identifies dirty target file in .agents' );
    is_deeply( $od, ['OTHER.md'],   'identifies unrelated dirty file in .agents' );

    # F17: Config::propose keeps # MISSING on comment line, so reload preserves clean id
    my $proposed = AAPP::Loop::Config::propose(
        {
            roles    => { implementer => { raw => 'antigravity:low' }, reviewer => { raw => 'claude:high' } },
            limits   => { max_rounds => 2, max_items => 5, max_tries => 3, max_request_turns => 3, retry_wait => 0, min_quota_plan => 30, min_quota_issue => 15 },
            commands => { allow => [ 'aapp commit', 'prove' ] },
            issues   => { send_notes => 0 },
            vendors  => {
                antigravity => { cmd => 'agy', model_low => 'gone-model', model_high => 'avail-model' },
                claude      => { cmd => 'claude', model_low => 'sonnet', effort_low => 'medium', model_high => 'opus', effort_high => 'medium' },
            },
        },
        { antigravity => ['avail-model'], claude => { sonnet => 'sonnet' } },
    );
    my $cf = "$tmp/proposed.conf";
    open( $fh, '>:utf8', $cf ) or die;
    print {$fh} $proposed;
    close($fh);
    my ( $lok, $lcfg, $lerr ) = AAPP::Loop::Config::load( $cf, explicit => 1 );
    ok( $lok, 'proposed config with missing model reloads cleanly' ) or diag($lerr);
    is( $lcfg->{vendors}{antigravity}{model_low}, 'gone-model', 'missing model id has no inline comment' );
};

subtest 'Queue collection reads kit Issue/Plan accessors directly (F1, F56)' => sub {
    my $tmp = tempdir( CLEANUP => 1 );
    require AAPP::Issue;
    require AAPP::Plan;
    my $forgot = 0;
    no warnings 'redefine';
    local *AAPP::Issue::forget_ledgers  = sub { $forgot++ };
    local *AAPP::Issue::queued_blockers = sub { return ('1') };
    local *AAPP::Issue::queued_work     = sub { return ('2') };
    local *AAPP::Plan::queue_entries    = sub { return ( { id => 'P-1' }, { id => 'P-2' } ) };

    my ( $ok, $q, $err ) = AAPP::Loop::_collect_queue( $tmp, { mode => 'all', ids => [] }, {} );
    ok( $ok, 'collect_queue succeeds via kit accessors' ) or diag($err);
    is( $forgot, 1, 'calls AAPP::Issue::forget_ledgers before reading queues' );
    is_deeply(
        [ map { "$_->{type}:$_->{id}" } @$q ],
        [ 'issue:#1', 'issue:#2', 'plan:P-1', 'plan:P-2' ],
        'issues (blockers then queued work) come before plans'
    );

    my ( $ok_named, $q_named ) = AAPP::Loop::_collect_queue( $tmp, { mode => 'plans', ids => ['P-9'] }, {} );
    ok( $ok_named, 'named plan mode succeeds' );
    is_deeply(
        [ map { "$_->{type}:$_->{id}:$_->{named}" } @$q_named ],
        ['plan:P-9:1'],
        'named plan preserves named flag'
    );
};

subtest 'Templates, help allow, findings done, and model check fail-closed (F25, F28, F35-F37)' => sub {
    # F35 & F36: templates instruct reading project rules first
    my $itpl = AAPP::Loop::Item::load_template( $TPL, 'implementer.md' );
    like( $itpl, qr/\.agents\/AGENTS\.md/, 'implementer template requires AGENTS.md' );
    like( $itpl, qr/\.agents\/PROJECT\.MD/, 'implementer template requires PROJECT.MD' );
    like( $itpl, qr/\.agents\/CODEMAP\.md/, 'implementer template requires CODEMAP.md' );
    like( $itpl, qr/aapp review fix/, 'implementer template mentions aapp review fix' );

    my $rtpl = AAPP::Loop::Item::load_template( $TPL, 'reviewer.md' );
    like( $rtpl, qr/\.agents\/AGENTS\.md/, 'reviewer template requires AGENTS.md' );
    like( $rtpl, qr/\.agents\/PROJECT\.MD/, 'reviewer template requires PROJECT.MD' );
    like( $rtpl, qr/\.agents\/CODEMAP\.md/, 'reviewer template requires CODEMAP.md' );

    # F37: Config::propose includes allow = aapp help
    my $prop = AAPP::Loop::Config::propose( undef, { antigravity => ['m1'], claude => { sonnet => 'sonnet' } } );
    like( $prop, qr/^allow = aapp help$/m, 'proposed config includes allow = aapp help' );

    # F25: mark_issue_findings_done preserves entries
    my $tmp = tempdir( CLEANUP => 1 );
    my $fp = AAPP::Loop::Item::write_issue_findings( $tmp, '#7', [ { file => 'x.pl', text => 'bug' } ], 'open' );
    ok( AAPP::Loop::Item::mark_issue_findings_done( $tmp, '#7' ), 'mark_issue_findings_done returns 1' );
    open( my $fh, '<:utf8', $fp ) or die;
    my $txt = do { local $/; <$fh> };
    close($fh);
    like( $txt, qr/^- \*\*F1\*\* .*`x\.pl` · bug — done$/m, 'marks F1 done using AAPP::Doc::Plan::finding_render format' );
    like( $txt, qr/^# Review findings for #7\b/m, 'findings heading uses single # (F51)' );

    # F28: _check_models_available fails closed when agy models fails
    my $bad_cfg = {
        vendors => { antigravity => { cmd => 'false' } },
        roles   => { implementer => { vendor => 'antigravity', model => 'm1' }, reviewer => { vendor => 'claude', model => 'opus' } },
    };
    my ( $ma_ok, $ma_err ) = AAPP::Loop::_check_models_available( $tmp, $bad_cfg );
    ok( !$ma_ok, '_check_models_available fails closed when models command fails' );
    like( $ma_err, qr/aapp-loop models/, 'error directs user to aapp-loop models' );
};

subtest 'End-to-end _run_item and base resolution with fake claude (F38-F41, F44-F46)' => sub {
    my $tmp  = tempdir( CLEANUP => 1 );
    my $repo = "$tmp/repo";
    my $bin  = "$tmp/bin";
    my $pdir = "$tmp/prompts";
    mkdir($repo) or die;
    mkdir($bin)  or die;
    mkdir($pdir) or die;
    mkdir("$repo/.plans") or die;
    mkdir("$repo/.plans/current") or die;
    mkdir("$repo/.agents") or die;

    # Initialize throwaway git repo with a feature branch (non-develop) and two commits.
    system( 'git', 'init', '-q', '-b', 'feature/x', $repo ) == 0 or die;
    system( 'git', '-C', $repo, 'config', 'user.name',  'Test' ) == 0 or die;
    system( 'git', '-C', $repo, 'config', 'user.email', 'test@example.com' ) == 0 or die;
    system( 'git', '-C', $repo, 'config', 'commit.gpgsign', 'false' ) == 0 or die;
    open( my $fh, '>', "$repo/.gitignore" ) or die;
    print {$fh} ".plans/\n.agents/\n";
    close($fh);
    open( $fh, '>', "$repo/a.txt" ) or die;
    print {$fh} "base\n";
    close($fh);
    system( 'git', '-C', $repo, 'add', '.gitignore', 'a.txt' ) == 0 or die;
    system( 'git', '-C', $repo, 'commit', '-qm', 'base' ) == 0 or die;
    chomp( my $base_sha = `git -C '$repo' rev-parse HEAD` );

    open( $fh, '>>', "$repo/a.txt" ) or die;
    print {$fh} "change\n";
    close($fh);
    system( 'git', '-C', $repo, 'add', 'a.txt' ) == 0 or die;
    system( 'git', '-C', $repo, 'commit', '-qm', 'change' ) == 0 or die;
    chomp( my $head_sha = `git -C '$repo' rev-parse HEAD` );

    # Plan file with Base pointing to $base_sha on feature/x (NOT develop!).
    my $pf = "$repo/.plans/current/P1-demo.md";
    open( $fh, '>:utf8', $pf ) or die;
    print {$fh} <<"MD";
# 🗺️ Plan P-1: Demo
* **Plan ID:** P-1
* **Status:** 🏁 Implemented
* **Base:** `$base_sha` (feature/x)
* **Commits:** `$head_sha`
<!-- AAPP-PROTOCOL:START v0.9.0 -->
<!-- AAPP-PROTOCOL:END -->

## 2. Technical Blueprint
Demo change.

## 🔨 3. Implementation Steps & Execution Checklist
- [x] Task 1.1: Edit a.txt

## 💥 4. Blast Radius & System Boundaries
- [ ] `a.txt` -> edit.

## 🔍 7. Implementation Review
- **F1** 2026-12-29 · Claude · `a.txt` · check trailing newline — declined: intentional
MD
    close($fh);

    # F45: _resolve_base_commit uses list-context $doc->base() (NOT hashref)
    my $got_base = AAPP::Loop::_resolve_base_commit( $repo, $repo, { file => '.plans/current/P1-demo.md' }, 0 );
    is( $got_base, $base_sha, '_resolve_base_commit reads sha from list-context $doc->base()' );

    # F41: _resolve_base_commit does not die on unreadable/missing plan file
    my $safe_base = eval { AAPP::Loop::_resolve_base_commit( $repo, $repo, { file => '.plans/current/MISSING.md' }, 0 ) };
    ok( !$@, '_resolve_base_commit does not die on missing plan file' ) or diag($@);

    # Fake aapp CLI returning real kit JSON shapes.
    my $aapp = "$bin/aapp";
    open( $fh, '>:utf8', $aapp ) or die;
    print {$fh} <<"PERL";
#!/usr/bin/env perl
use strict;
use warnings;
my \$cmd = join(' ', \@ARGV);
if (\$cmd =~ /^plan status P-1/) {
    print '{"status":"implemented","status_label":"Implemented","file":".plans/current/P1-demo.md","targets":[{"path":"a.txt"}]}';
    exit 0;
}
if (\$cmd =~ /^amend status/) {
    print '{"requests":[],"deviations":[]}';
    exit 0;
}
if (\$cmd =~ /^review check/) {
    exit 0;
}
if (\$cmd =~ /^review flag/) {
    exit 0;
}
if (\$cmd =~ /^issue list json/) {
    print '{"issues":[{"id":"#9","symptom":"breaks badly","notes":1,"location":"`a.txt`"}]}';
    exit 0;
}
if (\$cmd =~ /^issue list note/) {
    print "real-note-evidence\\n";
    exit 0;
}
exit 0;
PERL
    close($fh);
    chmod( 0755, $aapp );

    # Fake claude CLI that saves its stdin prompt and returns a clean JSON verdict.
    my $claude = "$bin/claude";
    open( $fh, '>', $claude ) or die;
    print {$fh} <<"PERL";
#!/usr/bin/env perl
use strict;
use warnings;
use JSON::PP ();
my \$prompt = do { local \$/; <STDIN> } // '';
my \$n = 0;
\$n++ while -e "$pdir/p\$n.txt";
open(my \$pf, '>', "$pdir/p\$n.txt") or die \$!;
print {\$pf} \$prompt;
close(\$pf);
my \$verdict = JSON::PP::encode_json({
    commit => '$head_sha', verdict => 'clean', findings => [], declines => [], design_notes => []
});
print JSON::PP::encode_json({ type => 'result', is_error => JSON::PP::false, result => \$verdict }), "\\n";
exit 0;
PERL
    close($fh);
    chmod( 0755, $claude );

    local $ENV{PATH} = "$bin:$ENV{PATH}";

    my $cfg = {
        roles    => { implementer => { vendor => 'claude', model => 'sonnet' }, reviewer => { vendor => 'claude', model => 'opus' } },
        limits   => { max_rounds => 2, max_items => 5, max_tries => 1, max_request_turns => 1, retry_wait => 0, min_quota_plan => 0, min_quota_issue => 0 },
        commands => { allow => ['aapp commit'] },
        issues   => { send_notes => 1 },
        signing  => {},
        vendors  => { claude => { cmd => $claude } },
    };
    my $state = AAPP::Loop::State->new( root => $repo );

    # F21: unnamed Implemented plan is skipped without starting claude
    my $skip_sum = AAPP::Loop::_run_item(
        repo => $repo, entry => { type => 'plan', id => 'P-1', named => 0 },
        cfg => $cfg, state => $state, sign_env => {}, test_cmd => 'true',
        tpl_dir => $TPL, quota_cache => {}, set_handle => sub {}, is_stopped => sub { 0 },
    );
    is( $skip_sum->{outcome}, 'skipped', 'unnamed Implemented plan is skipped (F21)' );
    ok( !-e "$pdir/p0.txt", 'skipped plan never invokes reviewer CLI' );

    # F38 + F44: named Implemented plan runs reviewer and passes §7 finding F1 into prompt
    my $rev_sum = AAPP::Loop::_run_item(
        repo => $repo, entry => { type => 'plan', id => 'P-1', named => 1 },
        cfg => $cfg, state => $state, sign_env => {}, test_cmd => 'true',
        tpl_dir => $TPL, quota_cache => {}, set_handle => sub {}, is_stopped => sub { 0 },
    );
    is( $rev_sum->{outcome}, 'implemented', 'named Implemented plan finishes clean review' );
    ok( -f "$pdir/p0.txt", 'reviewer prompt captured' );
    open( $fh, '<:utf8', "$pdir/p0.txt" ) or die;
    my $rev_prompt = do { local $/; <$fh> };
    close($fh);
    like( $rev_prompt, qr/F1 \(declined: intentional\)/, 'reviewer prompt includes §7 finding and decline reason (F38)' );
    like( $rev_prompt, qr/change/, 'reviewer prompt includes diff from plan Base commit (F45)' );

    # Re-run on same clean HEAD skips reviewer unless rereview => 1
    my $skip2 = AAPP::Loop::_run_item(
        repo => $repo, entry => { type => 'plan', id => 'P-1', named => 1 },
        cfg => $cfg, state => $state, sign_env => {}, test_cmd => 'true',
        tpl_dir => $TPL, quota_cache => {}, set_handle => sub {}, is_stopped => sub { 0 },
    );
    is( $skip2->{outcome}, 'implemented', 're-run on clean HEAD stays implemented' );
    ok( !-e "$pdir/p1.txt", 're-run on clean HEAD skips reviewer CLI' );
    like( $skip2->{reason}, qr/already reviewed clean/, 'reports already reviewed clean reason' );

    my $rr_sum = AAPP::Loop::_run_item(
        repo => $repo, entry => { type => 'plan', id => 'P-1', named => 1 },
        cfg => $cfg, state => $state, sign_env => {}, test_cmd => 'true',
        tpl_dir => $TPL, rereview => 1, quota_cache => {}, set_handle => sub {}, is_stopped => sub { 0 },
    );
    is( $rr_sum->{outcome}, 'implemented', 'rereview finishes clean' );
    ok( -f "$pdir/p1.txt", 'rereview invokes reviewer CLI on same HEAD' );
};

subtest 'Kit reuse regression checks (F52, F53, F54, F55)' => sub {
    my $tmp = tempdir( CLEANUP => 1 );

    # F52: ticking 1.1 must not tick "Task 2.1: the parser, after 1.1"
    my $pf = "$tmp/P52.md";
    open( my $fh, '>:utf8', $pf ) or die $!;
    print {$fh} "## 🔨 3. Implementation Steps\n- [ ] Task 1.1: first\n- [ ] Task 2.1: the parser, after 1.1\n## 💥 4. Blast Radius\n";
    close($fh);
    my ( $tok, $ticked ) = AAPP::Loop::Item::tick_plan_tasks( $pf, ['1.1'] );
    ok( $tok, 'F52: ticks task 1.1' );
    is_deeply( $ticked, ['1.1'], 'F52: reports only 1.1' );
    open( $fh, '<:utf8', $pf ) or die $!;
    my $after = do { local $/; <$fh> };
    close($fh);
    like( $after, qr/^- \[x\] Task 1\.1: first$/m, 'F52: Task 1.1 is ticked' );
    like( $after, qr/^- \[ \] Task 2\.1: the parser, after 1\.1$/m, 'F52: Task 2.1 mentioning 1.1 stays unticked' );

    # F53: uncommitted_work handles globs and new folders inside .agents
    my $repo = "$tmp/repo";
    mkdir($repo) or die;
    system( 'git', 'init', '-q', '-b', 'develop', $repo ) == 0 or die;
    system( 'git', '-C', $repo, 'config', 'user.email', 't@t' ) == 0 or die;
    system( 'git', '-C', $repo, 'config', 'user.name', 't' ) == 0 or die;
    mkdir("$repo/.plans") or die;
    mkdir("$repo/.plans/current") or die;
    mkdir("$repo/.agents") or die;
    system( 'git', 'init', '-q', '-b', 'agents', "$repo/.agents" ) == 0 or die;
    mkdir("$repo/.agents/skills") or die;
    mkdir("$repo/.agents/docs") or die;
    open( $fh, '>:utf8', "$repo/.agents/skills/a.md" ) or die;
    print {$fh} "skill\n";
    close($fh);
    open( $fh, '>:utf8', "$repo/.agents/docs/new.md" ) or die;
    print {$fh} "new doc\n";
    close($fh);
    my $p53 = "$repo/.plans/current/P53-glob.md";
    open( $fh, '>:utf8', $p53 ) or die $!;
    print {$fh} <<'MD';
# Plan P-53: Glob
* **ID:** `P-53`
* **Status:** ⚡ In Development
* **Type:** Feature
<!-- AAPP-PROTOCOL:START -->
## 💥 4. Blast Radius & System Boundaries
### 📂 Target Files
- `.agents/skills/**` -> skill files.
- `.agents/docs/new.md` -> new doc.
MD
    close($fh);
    # F53 runs in a fresh perl process because AAPP::Paths::resolve caches the repo root per process.
    my $f53_out = qx($^X -Ilib -MAAPP::Loop::Kit -MAAPP::Loop::Item -MJSON::PP -e 'AAPP::Loop::Kit::load_kit(); chdir \$ARGV[0] or die; my (\$t,\$o)=AAPP::Loop::Item::agents_dirty_files(\$ARGV[0], [], \$ARGV[1]); print JSON::PP->new->encode({t=>\$t,o=>\$o})' \Q$repo\E \Q$p53\E);
    my $f53_data = eval { JSON::PP->new->decode($f53_out) } // {};
    is_deeply( $f53_data->{t}, [ 'docs/new.md', 'skills/a.md' ], 'F53: detects dirty glob and new file in .agents' );
    is_deeply( $f53_data->{o}, [], 'F53: no spurious unrelated dirty files' );

    # F54: commit.gpgsign = yes is treated as enabled signing
    my $srepo = "$tmp/srepo";
    mkdir($srepo) or die;
    system( 'git', 'init', '-q', '-b', 'develop', $srepo ) == 0 or die;
    system( 'git', '-C', $srepo, 'config', 'commit.gpgsign', 'yes' ) == 0 or die;
    my ( $sok, undef, $serr ) = AAPP::Loop::Signing::prepare( repo => $srepo, config => {}, libexec => '' );
    ok( !$sok, 'F54: commit.gpgsign=yes requires [signing] config' );
    like( $serr, qr/commit\.gpgsign/, 'F54: error mentions commit.gpgsign' );

    # F55: recorded worktree that is missing must refuse, not fall back to main checkout
    my $p55 = "$repo/.plans/current/P55-missing-wt.md";
    open( $fh, '>:utf8', $p55 ) or die $!;
    print {$fh} <<'MD';
# Plan P-55: Missing WT
* **ID:** `P-55`
* **Status:** ⚡ In Development
* **Type:** Feature
* **Worktree:** .workspace/P55-gone (plan/P55-missing-wt)
<!-- AAPP-PROTOCOL:START -->
MD
    close($fh);
    my ( $wt55, $wt_err55 ) = AAPP::Loop::_resolve_item_worktree( $repo, 'P-55', 0, { stdout => '', stderr => '' }, $p55 );
    ok( !defined $wt55, 'F55: missing recorded worktree returns undef' );
    like( $wt_err55, qr/missing/, 'F55: error explains recorded worktree is missing' );
};

subtest 'Turn log uniqueness, verdict consistency, and SSH_AUTH_SOCK clearing' => sub {
    my $tmp = tempdir( CLEANUP => 1 );
    my $st  = AAPP::Loop::State->new( root => $tmp );
    my $p1  = $st->save_turn_output( 'P-1', 1, 'implementer', 1, "first\n" );
    my $p2  = $st->save_turn_output( 'P-1', 1, 'implementer', 1, "second\n" );
    isnt( $p1, $p2, 'save_turn_output never overwrites an existing log file' );
    ok( -f $p1 && -f $p2, 'both turn log files exist on disk' );
    like( $p2, qr/-t1-2\.log$/, 'second turn log gets -2 suffix' );

    my ($ok_empty) = AAPP::Loop::Item::validate_verdict( '{"commit":"1234567","verdict":"findings","findings":[],"declines":[],"design_notes":[]}', '1234567', 0 );
    ok( !$ok_empty, 'rejects findings verdict with empty findings and declines' );
    my ($ok_clean_f) = AAPP::Loop::Item::validate_verdict( '{"commit":"1234567","verdict":"clean","findings":[{"file":"a.pl","text":"bug"}],"declines":[],"design_notes":[]}', '1234567', 0 );
    ok( !$ok_clean_f, 'rejects clean verdict with non-empty findings' );

    my $srepo = "$tmp/srepo_agent";
    mkdir($srepo) or die;
    system( 'git', 'init', '-q', '-b', 'develop', $srepo ) == 0 or die;
    system( 'git', '-C', $srepo, 'config', 'commit.gpgsign', 'true' ) == 0 or die;
    my $key = "$tmp/k_ed25519";
    open( my $kfh, '>', $key ) or die;
    print {$kfh} "dummy\n";
    close($kfh);
    chmod( 0600, $key ) or die;
    my ( $sok, $senv, $serr ) = AAPP::Loop::Signing::prepare( repo => $srepo, config => { format => 'ssh', key => $key, passphrase_cmd => '/bin/echo pw' }, libexec => '' );
    ok( $sok, 'signing prepare succeeds with passphrase_cmd' ) or diag($serr);
    ok( exists $senv->{SSH_AUTH_SOCK} && !defined $senv->{SSH_AUTH_SOCK}, 'clears SSH_AUTH_SOCK even when passphrase_cmd is set' );

    my ( $rr_ok, $rr_opts ) = AAPP::Loop::parse_args( 'plans', 'P-1', 'rereview' );
    ok( $rr_ok && $rr_opts->{rereview}, 'parse_args accepts rereview keyword' );
    my ( $def_ok, $def_opts ) = AAPP::Loop::parse_args( 'plans', 'P-1' );
    ok( $def_ok && !$def_opts->{rereview}, 'rereview defaults to false' );
};

subtest 'External log layout, fail-closed env, and multi-source summary (P-3)' => sub {
    my $tmp = tempdir( CLEANUP => 1 );
    my $st  = AAPP::Loop::State->new( root => $tmp );
    my $rid = AAPP::Loop::Kit::repo_id($tmp);
    like( $st->{dir}, qr{\Q$rid\E\z}, 'state dir ends with repo_id' );
    ok( index( $st->{dir}, $TEST_ENV->state_dir() ) == 0, 'uses isolated XDG_STATE_HOME by default' );
    like( $st->state_path('P-1'), qr{/state/P-1\.json\z}, 'item state lives under state/<item-id>.json' );
    ok( !-d File::Spec->catdir( $tmp, '.plans', 'pickup', 'scratch', 'loop' ), 'creates no runtime dir inside repo' );

    my $sum = $st->format_summary( config_sources => [ '/etc/aapp/loop.conf', '/tmp/override.conf' ], explicit_config => 1 );
    like( $sum, qr{config: /etc/aapp/loop\.conf -> /tmp/override\.conf \(explicit last\)}, 'format_summary prints merged config sources' );

    if ( $> != 0 ) {
        local $ENV{XDG_STATE_HOME} = '';
        local $ENV{HOME}           = '';
        eval { AAPP::Loop::State::default_log_root() };
        like( $@, qr/cannot resolve log directory/, 'fails closed when unprivileged without XDG_STATE_HOME or HOME' );
    }
};

subtest 'Isolation settings file mode and cleanup (P-4)' => sub {
    my $tmp  = tempdir( CLEANUP => 1 );
    my $vc   = AAPP::Loop::Vendor::get('antigravity');
    my $cfg  = {
        isolation => { agent_user => 'aapp-agent' },
        commands  => { allow => ['git status'] },
        roles     => { implementer => { vendor => 'antigravity', model => 'm1' } },
        vendors   => { antigravity => { cmd => 'agy' } },
    };
    my $sfile;
    my $cmd = AAPP::Loop::_build_vendor_cmd( $vc, $cfg, 'implementer', $tmp, \$sfile, undef, ['git status'] );
    ok( defined $sfile && -f $sfile, 'isolated settings file created' );
    my ($sdir) = $sfile =~ m{^(.*)/settings\.json\z};
    ok( defined $sdir && -d $sdir, 'isolated settings file lives in dedicated temp dir' );
    my @dst = stat($sdir);
    my @fst = stat($sfile);
    is( $dst[2] & 0777, 0750, 'settings dir mode is 0750 (group traversable)' );
    is( $fst[2] & 0777, 0640, 'settings file mode is 0640 (group readable)' );
    ok( ref $cmd eq 'ARRAY' && @$cmd, 'build_cmd returns command list' );
    AAPP::Loop::_cleanup_settings($sfile);
    ok( !-e $sfile && !-d $sdir, '_cleanup_settings removes both file and temp dir' );
};

subtest '.git/config SHA-256 check, symlinks, includes, and config.worktree (P-6)' => sub {
    my $tmp  = tempdir( CLEANUP => 1 );
    my $repo = "$tmp/repo";
    mkdir($repo) or die $!;
    system( 'git', 'init', '-q', '-b', 'develop', $repo ) == 0 or die;

    # 1. Baseline hash succeeds and is deterministic.
    my ( $ok1, $h1, $e1 ) = AAPP::Loop::hash_git_config($repo);
    ok( $ok1, 'hash_git_config succeeds on clean repo' ) or diag($e1);
    like( $h1, qr/\A[0-9a-f]{64}\z/, 'returns 64-hex SHA-256 digest' );

    # 2. Tampering .git/config changes digest and _verify_git_config logs config_tamper.
    open( my $cfh, '>>:raw', "$repo/.git/config" ) or die $!;
    print {$cfh} "\n[core]\n\tfsmonitor = /tmp/evil\n";
    close($cfh);
    my ( $ok2, $h2 ) = AAPP::Loop::hash_git_config($repo);
    ok( $ok2 && $h2 ne $h1, 'modifying .git/config changes digest' );

    my $st = AAPP::Loop::State->new( root => $repo );
    my $stderr_buf = '';
    {
        local *STDERR;
        open( STDERR, '>', \$stderr_buf ) or die $!;
        my ( $vok, $verr ) = AAPP::Loop::_verify_git_config( $repo, $repo, $h1, $st, 'P-6', 'implementer' );
        ok( !$vok, '_verify_git_config fails on digest mismatch' );
        like( $verr, qr/\.git\/config changed/, 'mismatch reason mentions .git/config' );
    }
    like( $stderr_buf, qr/aapp-loop: \.git\/config changed during agent turn; stopping run/, 'stderr reports config tamper' );
    open( my $efh, '<:utf8', $st->{events_file} ) or die $!;
    my $ev_raw = do { local $/; <$efh> };
    close($efh);
    like( $ev_raw, qr/"event":"config_tamper"/, 'events.jsonl records config_tamper event' );

    # 3. [include] file is hashed into digest.
    my $inc = "$tmp/extra.gitconfig";
    open( my $ifh, '>:raw', $inc ) or die $!;
    print {$ifh} "[user]\n\tname = One\n";
    close($ifh);
    open( my $cfh2, '>>:raw', "$repo/.git/config" ) or die $!;
    print {$cfh2} "\n[include]\n\tpath = $inc\n";
    close($cfh2);
    my ( $ok_inc1, $h_inc1, $e_inc1 ) = AAPP::Loop::hash_git_config($repo);
    ok( $ok_inc1, 'hash_git_config hashes [include] target' ) or diag($e_inc1);
    open( my $ifh2, '>:raw', $inc ) or die $!;
    print {$ifh2} "[user]\n\tname = Two\n";
    close($ifh2);
    my ( $ok_inc2, $h_inc2 ) = AAPP::Loop::hash_git_config($repo);
    ok( $ok_inc2 && $h_inc2 ne $h_inc1, 'changing [include] file changes digest' );

    # 4. extensions.worktreeConfig hashes config.worktree.
    open( my $cfh3, '>>:raw', "$repo/.git/config" ) or die $!;
    print {$cfh3} "\n[extensions]\n\tworktreeConfig = true\n";
    close($cfh3);
    my ( $ok_wt0, $h_wt0 ) = AAPP::Loop::hash_git_config( $repo, $repo );
    ok( $ok_wt0, 'hash_git_config succeeds when worktreeConfig enabled and config.worktree absent' );
    open( my $wfh, '>:raw', "$repo/.git/config.worktree" ) or die $!;
    print {$wfh} "[core]\n\tsparseCheckout = true\n";
    close($wfh);
    my ( $ok_wt1, $h_wt1 ) = AAPP::Loop::hash_git_config( $repo, $repo );
    ok( $ok_wt1 && $h_wt1 ne $h_wt0, 'creating config.worktree changes digest' );

    # 5. Symlink refusal on .git/config.
    my $srepo = "$tmp/symrepo";
    mkdir($srepo) or die $!;
    system( 'git', 'init', '-q', '-b', 'develop', $srepo ) == 0 or die;
    rename( "$srepo/.git/config", "$tmp/real-config" ) or die $!;
    symlink( "$tmp/real-config", "$srepo/.git/config" ) or die $!;
    my ( $ok_sym, undef, $e_sym ) = AAPP::Loop::hash_git_config($srepo);
    ok( !$ok_sym, 'refuses symlink .git/config' );
    like( $e_sym, qr/symlink/i, 'symlink refusal diagnostic mentions symlink' );
};

subtest 'Gate A runs tests as agent_user without signing secrets (P-6)' => sub {
    my $tmp = tempdir( CLEANUP => 1 );
    system( 'git', 'init', '-q', '-b', 'develop', $tmp ) == 0 or die;

    my @calls;
    my $orig_run = \&AAPP::Loop::Runner::run;
    no warnings 'redefine';
    local *AAPP::Loop::Runner::run = sub {
        my (%opt) = @_;
        push @calls, \%opt;
        return { exit_code => 0, stdout => '', stderr => '' };
    };

    my $iso_env = { AAPP_LIB => '/usr/local/share/aapp-kit/lib', %{ AAPP::Loop::Signing::isolated_env() } };
    my $ga = AAPP::Loop::Item::check_gate_a(
        worktree   => $tmp,
        is_issue   => 1,
        test_cmd   => 'prove -lr t/',
        commit     => 'abcdef1234567',
        agent_user => 'aapp-agent',
        test_env   => $iso_env,
    );
    ok( $ga->{ok}, 'Gate A passes with mocked runner' ) or diag( join '; ', @{ $ga->{reasons} } );
    my ($test_call) = grep { ref $_->{cmd} eq 'ARRAY' && $_->{cmd}[0] eq 'sh' } @calls;
    ok( $test_call, 'captured Gate A test invocation' );
    is( $test_call->{agent_user}, 'aapp-agent', 'Gate A passes agent_user to Runner::run' );
    ok( ref $test_call->{env} eq 'HASH', 'Gate A passes test_env' );
    ok( !defined $test_call->{env}{AAPP_LOOP_SIGN_SOCK},      'Gate A test env has no signing socket' );
    ok( !defined $test_call->{env}{AAPP_LOOP_PASSPHRASE_CMD}, 'Gate A test env has no passphrase cmd' );

    # Single-user mode omits agent_user.
    @calls = ();
    my $ga2 = AAPP::Loop::Item::check_gate_a(
        worktree => $tmp,
        is_issue => 1,
        test_cmd => 'prove -lr t/',
        commit   => 'abcdef1234567',
    );
    ok( $ga2->{ok}, 'Gate A passes in single-user mode' );
    my ($tc2) = grep { ref $_->{cmd} eq 'ARRAY' && $_->{cmd}[0] eq 'sh' } @calls;
    ok( !defined $tc2->{agent_user}, 'single-user Gate A does not set agent_user' );
};

subtest 'Run-start kit settings snapshot and implementer_prompt active settings (P-6)' => sub {
    my $tmp = tempdir( CLEANUP => 1 );
    system( 'git', 'init', '-q', '-b', 'develop', $tmp ) == 0 or die;
    system( 'git', '-C', $tmp, 'config', 'aapp.testCommand', 'prove -lr t/' ) == 0 or die;
    system( 'git', '-C', $tmp, 'config', 'aapp.integrate',   'manual' )       == 0 or die;
    system( 'git', '-C', $tmp, 'config', 'aapp.commitMode',  'atomic' )       == 0 or die;

    my $prev_cwd = Cwd::getcwd();
    chdir($tmp) or die $!;
    local $ENV{REPO_ROOT}         = $tmp;
    local $ENV{AAPP_REPO_ROOT}    = $tmp;
    local $ENV{AAPP_SYS_CONF_DIR} = "$tmp/no-sysconf";
    require AAPP::Config;
    AAPP::Config::reset();
    my $snap = AAPP::Loop::_load_kit_settings();
    is( $snap->{test_cmd},    'prove -lr t/', 'snapshot captures aapp.testCommand' );
    is( $snap->{integrate},   'manual',       'snapshot captures aapp.integrate' );
    is( $snap->{commit_mode}, 'atomic',       'snapshot captures aapp.commitMode' );

    # Mid-run git config mutation does not affect already-captured snapshot.
    system( 'git', '-C', $tmp, 'config', 'aapp.integrate', 'squash' ) == 0 or die;
    AAPP::Config::reset();
    is( $snap->{integrate}, 'manual', 'snapshot remains immune to mid-run .git/config changes' );
    chdir($prev_cwd) or die $!;
    AAPP::Config::reset();

    my $kit_settings = {
        test_cmd               => 'prove -lr t/',
        commit_mode            => 'atomic',
        changelog_mode         => 'plan',
        ai_attribution         => 'none',
        subject_max_len        => 72,
        changelog_max_len      => 300,
        dev_branch             => 'develop',
        require_gpg_signing    => 'true',
        fix_max_files          => 3,
        fix_max_lines          => '0',
        max_emergency_hotfixes => 2,
    };

    my $tpl_dir = File::Spec->catdir( Cwd::realpath( File::Basename::dirname( File::Basename::dirname($0) ) ), 'templates', 'loop' );
    my $plan_p  = AAPP::Loop::Item::implementer_prompt(
        templates_dir => $tpl_dir,
        is_issue      => 0,
        id            => 'P-6',
        round         => 1,
        kit_settings  => $kit_settings,
    );
    like( $plan_p, qr/### Active Repository Settings \(read-only\)/, 'plan prompt includes Active Repository Settings header' );
    like( $plan_p, qr/`testCommand`: `prove -lr t\/`/,              'plan prompt includes testCommand' );
    like( $plan_p, qr/`commitMode`: `atomic`/,                      'plan prompt includes commitMode' );
    like( $plan_p, qr/`maxEmergencyHotfixes`: `2`/,                 'plan prompt includes maxEmergencyHotfixes' );
    unlike( $plan_p, qr/`fixMaxFiles`/,                             'plan prompt omits issue-only fixMaxFiles' );

    my $issue_p = AAPP::Loop::Item::implementer_prompt(
        templates_dir => $tpl_dir,
        is_issue      => 1,
        id            => '#42',
        round         => 1,
        kit_settings  => $kit_settings,
    );
    like( $issue_p, qr/`fixMaxFiles`: `3`/,                  'issue prompt includes fixMaxFiles' );
    like( $issue_p, qr/`fixMaxLines`: `0` \(0 = disabled\)/, 'issue prompt includes fixMaxLines with 0 = disabled note' );
    unlike( $issue_p, qr/`maxEmergencyHotfixes`/,            'issue prompt omits plan-only maxEmergencyHotfixes' );
};

subtest 'Run exit code: precedence' => sub {
    my $code = AAPP::Loop->can('_run_exit_code');
    ok( $code, '_run_exit_code exists' ) or return;
    is( $code->( 0,   0, undef ),       0,   'clean run exits 0' );
    is( $code->( 0,   0, 'quota low' ), 75,  'early stop exits 75' );
    is( $code->( 0,   1, undef ),       1,   'bad item exits 1' );
    is( $code->( 0,   1, 'quota low' ), 1,   'bad item wins over early stop' );
    is( $code->( 130, 1, 'quota low' ), 130, 'SIGINT wins over everything' );
    is( $code->( 143, 0, undef ),       143, 'SIGTERM exits 143' );
    is( $code->( 1,   0, 'quota low' ), 1,   'tampering wins over early stop' );
};

subtest 'Queue loop: exit code, run_end reason and item_skip on early stops' => sub {
    require AAPP::Constants;
    require AAPP::Paths;
    my $cwd = Cwd::getcwd();

    # Runs main() on a queue of plans with pre-flight stubbed. quota and paused are the
    # successive answers of each check (the first paused answer is the startup check).
    my $run = sub {
        my (%opt)  = @_;
        my $repo   = Cwd::realpath( tempdir( CLEANUP => 1 ) );
        my @quota  = @{ $opt{quota}  // [] };
        my @paused = @{ $opt{paused} // [] };
        my %out    = %{ $opt{outcomes} // {} };
        mkdir("$repo/.plans") or die $!;

        no warnings 'redefine';
        local *AAPP::Loop::Kit::load_kit          = sub { ( 1, '/nonexistent-kit', undef ) };
        local *AAPP::Loop::Config::load           = sub {
            return ( 0, undef, 'no config file found' ) if $opt{no_config};
            return ( 1, { path => '/tmp/loop.conf', sources => ['/tmp/loop.conf'], limits => { max_items => 5 }, vendors => {}, logs => {}, signing => {} }, undef );
        };
        local *AAPP::Loop::_load_kit_settings      = sub { { test_cmd => 'true', plan_worktrees => 'on' } };
        local *AAPP::Paths::lock_acquire           = sub { ( AAPP::Constants::RETURN_OK(), '' ) };
        local *AAPP::Paths::lock_release           = sub { 1 };
        local *AAPP::Loop::_check_models_available = sub { ( 1, undef ) };
        local *AAPP::Loop::Signing::prepare        = sub { ( 1, {}, undef ) };
        local *AAPP::Loop::Signing::test_signature = sub { ( 1, undef ) };
        local *AAPP::Loop::_collect_queue = sub { ( 1, [ map { { type => 'plan', id => $_, named => 0 } } qw(P-1 P-2 P-3) ], undef ) };
        local *AAPP::Loop::_is_paused     = sub { shift(@paused) // 0 };
        local *AAPP::Loop::_check_quota   = sub { my $why = shift @quota; defined $why ? ( 0, $why ) : ( 1, undef ) };
        local *AAPP::Loop::_run_item      = sub {
            my (%a) = @_;
            return { id => $a{entry}{id}, outcome => $out{ $a{entry}{id} } // 'done', rounds => 1, tries => 1 };
        };
        local @ENV{qw(REPO_ROOT AAPP_REPO_ROOT)} = ( $repo, $repo );

        my ( $stdout, $stderr ) = ( '', '' );
        my $rc;
        chdir($repo) or die $!;
        my $ok = eval {
            local ( *STDOUT, *STDERR );
            open( STDOUT, '>:utf8', \$stdout ) or die $!;
            open( STDERR, '>:utf8', \$stderr ) or die $!;
            $rc = AAPP::Loop::main( [ 'plans', @{ $opt{args} // [] } ], base_dir => $ROOT );
            1;
        };
        my $err = $@;
        chdir($cwd) or die $!;
        die $err if !$ok;

        my $file = AAPP::Loop::State->new( root => $repo )->{events_file};
        my @events;
        if ( open( my $fh, '<:raw', $file ) ) {
            @events = map { JSON::PP::decode_json($_) } <$fh>;
            close($fh);
        }
        my ($end) = grep { $_->{event} eq 'run_end' } @events;
        my %skip = map { $_->{id} => $_->{reason} } grep { $_->{event} eq 'item_skip' } @events;
        return { rc => $rc, end => $end, skip => \%skip, events => \@events, stdout => $stdout, stderr => $stderr };
    };

    my $r = $run->();
    is( $r->{rc}, 0, 'full run exits 0' );
    is( $r->{end}{exit_code}, 0, 'full run: run_end agrees' );
    ok( !exists $r->{end}{reason}, 'full run: run_end has no reason' );

    $r = $run->( quota => ['quota low'] );
    is( $r->{rc}, 75, 'quota stop before the first item exits 75' );
    is( $r->{end}{exit_code}, 75, 'quota stop: run_end agrees' );
    is( $r->{end}{reason}, 'quota low', 'quota stop: run_end names the reason' );
    is_deeply( $r->{skip}, { map { $_ => 'quota low' } qw(P-1 P-2 P-3) }, 'every item held back by quota has an item_skip' );

    $r = $run->( quota => [ undef, 'quota low' ] );
    is( $r->{rc}, 75, 'quota stop after a finished item exits 75' );
    is_deeply( [ sort keys %{ $r->{skip} } ], [qw(P-2 P-3)], 'only the items held back are skipped' );

    $r = $run->( paused => [ 0, 0, 1 ] );
    is( $r->{rc}, 75, 'pause during the run exits 75' );
    is( $r->{end}{exit_code}, 75, 'pause: run_end agrees' );
    is( $r->{end}{reason}, 'repository paused', 'pause: run_end names the reason' );

    $r = $run->( args => [ 'limit', '1' ] );
    is( $r->{rc}, 0, 'reaching the item limit exits 0' );
    ok( !exists $r->{end}{reason}, 'item limit: run_end has no reason' );
    like( $r->{stdout}, qr/P-2\s+not started/, 'item limit: the rest is not started' );

    $r = $run->( outcomes => { 'P-1' => 'failed' }, quota => [ undef, 'quota low' ] );
    is( $r->{rc}, 1, 'failed item followed by a quota stop exits 1' );
    is( $r->{end}{exit_code}, 1, 'failed item: run_end agrees' );
    is( $r->{end}{reason}, 'quota low', 'failed item: run_end still names the early stop' );

    $r = $run->( paused => [1] );
    is( $r->{rc}, 75, 'repository already paused at startup exits 75' );
    like( $r->{stderr}, qr/repository is paused/, 'startup pause explains itself on stderr' );
    is( scalar @{ $r->{events} }, 0, 'startup pause writes no events' );

    $r = $run->( no_config => 1 );
    is( $r->{rc}, 1, 'another startup refusal still exits 1' );
};

done_testing();
