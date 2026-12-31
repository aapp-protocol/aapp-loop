package AAPP::Loop;

use strict;
use warnings;
use utf8;
use v5.26;

use Cwd            ();
use Digest::SHA    ();
use File::Basename ();
use File::Path     ();
use File::Spec     ();
use File::Temp     ();
use JSON::PP       ();
use POSIX          ();

use AAPP::Loop::Config  ();
use AAPP::Loop::Item    ();
use AAPP::Loop::Kit     ();
use AAPP::Loop::Runner  ();
use AAPP::Loop::Signing ();
use AAPP::Loop::State   ();
use AAPP::Loop::Vendor  ();

# EX_TEMPFAIL: the run was held back by low quota or a pause; running it again later can succeed.
use constant EXIT_STOPPED_EARLY => 75;

# Usage     : my ($ok, $opts, $err) = AAPP::Loop::parse_args(@argv)
# Purpose   : Parses bare-token CLI arguments (plans|issues|all|models, ids, limit, rereview, config, kit).
#             Unknown words are refused.
# Returns   : (1, \%opts, undef) or (0, undef, $error).
sub parse_args
{
    my (@argv) = @_;
    return ( 0, undef, 'usage: aapp-loop (plans|issues|all|models) [<id>...] [limit <n>] [rereview] [config <path>] [kit <path>]' )
        unless @argv;

    my $mode = shift @argv;
    unless ( $mode eq 'plans' || $mode eq 'issues' || $mode eq 'all' || $mode eq 'models' ) {
        return ( 0, undef, "unknown command '$mode' (expected: plans, issues, all, models)" );
    }

    my %opts = (
        mode     => $mode,
        ids      => [],
        limit    => undef,
        rereview => 0,
        config   => undef,
        kit      => undef,
    );

    while (@argv) {
        my $tok = shift @argv;
        if ( $tok eq 'limit' ) {
            my $n = shift @argv;
            return ( 0, undef, 'limit requires a positive integer' ) unless defined $n && $n =~ /^\d+$/ && $n >= 1;
            $opts{limit} = 0 + $n;
        }
        elsif ( $tok eq 'rereview' ) {
            $opts{rereview} = 1;
        }
        elsif ( $tok eq 'config' ) {
            my $p = shift @argv;
            return ( 0, undef, 'config requires a path' ) unless defined $p && $p ne '';
            $opts{config} = $p;
        }
        elsif ( $tok eq 'kit' ) {
            my $p = shift @argv;
            return ( 0, undef, 'kit requires a path' ) unless defined $p && $p ne '';
            $opts{kit} = $p;
        }
        elsif ( $mode eq 'plans' || $mode eq 'issues' ) {
            if ( $tok =~ /^-/ ) {
                return ( 0, undef, "unknown option '$tok' (use bare tokens, not --flags)" );
            }
            push @{ $opts{ids} }, $tok;
        }
        else {
            return ( 0, undef, "unknown argument '$tok' for '$mode'" );
        }
    }

    return ( 1, \%opts, undef );
}

# Usage     : my $exit_code = AAPP::Loop::main(\@argv, base_dir => $dir)
# Purpose   : Entry dispatcher for aapp-loop commands.
# Returns   : Exit code 0 (no bad item), 1 (refusal, tampering or bad item), 75 (stopped early by
#             low quota or a pause), 130 (SIGINT), or 143 (SIGTERM).
sub main
{
    my ( $argv, %ctx ) = @_;
    my $base_dir = $ctx{base_dir} // File::Basename::dirname( Cwd::realpath($0) );
    my $libexec  = File::Spec->catdir( $base_dir, 'libexec' );
    my $tpl_dir  = File::Spec->catdir( $base_dir, 'templates', 'loop' );

    my ( $aok, $opts, $aerr ) = parse_args(@$argv);
    if ( !$aok ) {
        print STDERR "aapp-loop: $aerr\n";
        return 1;
    }

    # 1. Load kit.
    my ( $kok, $kit_base, $kerr ) = AAPP::Loop::Kit::load_kit( $opts->{kit} );
    if ( !$kok ) {
        print STDERR "aapp-loop: $kerr\n";
        return 1;
    }

    if ( $opts->{mode} eq 'models' ) {
        return cmd_models( $opts, $kit_base );
    }

    my $repo = Cwd::getcwd();
    if ( !-d "$repo/.plans" ) {
        print STDERR "aapp-loop: must be run in a repository with .plans/\n";
        return 1;
    }
    $ENV{REPO_ROOT} = $ENV{AAPP_REPO_ROOT} = $repo;

    if ( _is_paused($repo) ) {
        print STDERR "aapp-loop: repository is paused; resume before running the loop\n";
        return EXIT_STOPPED_EARLY;
    }

    # 2. Load 3-tier config (central -> per-repo -> cli).
    my $explicit = defined $opts->{config} ? 1 : 0;
    my ( $cok, $cfg, $cerr ) = AAPP::Loop::Config::load( $opts->{config}, repo => $repo, explicit => $explicit );
    if ( !$cok ) {
        print STDERR "aapp-loop: $cerr\n";
        return 1;
    }

    # 2.5. Verify [isolation] OS accounts exist at preflight (keeps Config::load tests portable).
    my $agent_user  = $cfg->{isolation}{agent_user};
    my $agent_group = $cfg->{isolation}{agent_group};
    if ( defined $agent_user && $agent_user ne '' ) {
        my @pw = getpwnam($agent_user);
        if ( !@pw ) {
            print STDERR "aapp-loop: isolation.agent_user '$agent_user' does not exist\n";
            return 1;
        }
        if ( $pw[2] == 0 ) {
            print STDERR "aapp-loop: isolation.agent_user '$agent_user' must not resolve to UID 0\n";
            return 1;
        }
        if ( defined $agent_group && $agent_group ne '' && !defined getgrnam($agent_group) ) {
            print STDERR "aapp-loop: isolation.agent_group '$agent_group' does not exist\n";
            return 1;
        }
    }

    # Vendors on PATH (when isolated, check inside agent_user context instead).
    if ( !defined $agent_user || $agent_user eq '' ) {
        for my $vname ( sort keys %{ $cfg->{vendors} } ) {
            my $cmd = $cfg->{vendors}{$vname}{cmd};
            if ( !AAPP::Loop::Kit::find_in_path($cmd) ) {
                print STDERR "aapp-loop: vendor command '$cmd' ($vname) not found on PATH\n";
                return 1;
            }
        }
    }

    # 3. Snapshot all kit settings once at startup (reads main.conf on system installs, P-6).
    my $kit_cfg  = _load_kit_settings();
    my $test_cmd = $kit_cfg->{test_cmd};
    if ( !defined $test_cmd || $test_cmd eq '' ) {
        print STDERR "aapp-loop: git config aapp.testCommand must be set before starting\n";
        return 1;
    }

    # 4. Acquire lock 'loop' (limit 0: fail immediately if another loop holds it).
    my $locked = 0;
    if ( eval { require AAPP::Paths; require AAPP::Constants; 1 } ) {
        my ( $lrc, $lmsg ) = AAPP::Paths::lock_acquire( 'loop', 0, 'loop', 'aapp.lockWait' );
        if ( !defined $lrc || $lrc != AAPP::Constants::RETURN_OK() ) {
            print STDERR 'aapp-loop: ' . ( $lmsg || 'another loop holds the lock for this repository' ) . "\n";
            return 1;
        }
        $locked = 1;
    }

    my $state = AAPP::Loop::State->new( root => $repo, log_dir => $cfg->{logs}{dir} );
    $state->event( 'run_start', mode => $opts->{mode}, config => $cfg->{path}, config_sources => $cfg->{sources}, explicit => $explicit ? JSON::PP::true : JSON::PP::false );

    # 5. Auth check for both vendors (routed as agent_user when isolation is enabled).
    my $iso_env = ( defined $agent_user && $agent_user ne '' ) ? AAPP::Loop::Signing::isolated_env() : undef;
    my $runner  = sub { AAPP::Loop::Runner::run( @_, cwd => $repo, ( $iso_env ? ( env => $iso_env, agent_user => $agent_user ) : () ) ) };
    for my $vname ( sort keys %{ $cfg->{vendors} } ) {
        my $vc = AAPP::Loop::Vendor::get($vname);
        my ( $ok, $err ) = $vc->auth_status( $cfg->{vendors}{$vname}{cmd}, $runner );
        if ( !$ok ) {
            _release_lock($locked);
            print STDERR "aapp-loop: $err\n";
            return 1;
        }
    }

    # 6. Model availability check.
    my ( $ma_ok, $ma_err ) = _check_models_available( $repo, $cfg );
    if ( !$ma_ok ) {
        _release_lock($locked);
        print STDERR "aapp-loop: $ma_err\n";
        return 1;
    }

    # 7. Signing preparation and test signature.
    my ( $sok, $sign_env, $serr ) = AAPP::Loop::Signing::prepare(
        repo    => $repo,
        config  => $cfg->{signing},
        libexec => $libexec,
    );
    if ( !$sok ) {
        _release_lock($locked);
        print STDERR "aapp-loop: $serr\n";
        return 1;
    }
    my ( $tok, $terr ) = AAPP::Loop::Signing::test_signature( repo => $repo, env => $sign_env );
    if ( !$tok ) {
        _release_lock($locked);
        print STDERR "aapp-loop: $terr\n";
        return 1;
    }

    $state->event( 'preflight', ok => JSON::PP::true );
    _log( "preflight ok (config=$cfg->{path}" . ( $explicit ? ', explicit' : '' ) . ')' );

    my ( $qok, $queue, $qerr ) = _collect_queue( $repo, $opts, $sign_env );
    if ( !$qok ) {
        _release_lock($locked);
        print STDERR "aapp-loop: $qerr\n";
        return 1;
    }

    # Remove findings files for issues that are no longer open (using kit active_ids, F25, F56).
    if ( $opts->{mode} eq 'issues' || $opts->{mode} eq 'all' ) {
        require AAPP::Issue;
        AAPP::Issue::forget_ledgers();
        my @open_nums = AAPP::Issue::active_ids();
        AAPP::Loop::Item::clean_closed_issue_findings( $repo, \@open_nums );
    }

    my $plan_worktrees = $kit_cfg->{plan_worktrees} // 'off';
    my $max_items      = $opts->{limit} // $cfg->{limits}{max_items};
    my $stop_code      = 0;
    my $tamper_stopped = 0;
    my $active_handle;
    my $active_proxy;
    my %quota_cache;
    my $quota_unknown_warned = 0;

    my $on_signal = sub {
        my ($sig) = @_;
        $stop_code = $sig eq 'TERM' ? 143 : 130;
        $state->event( 'signal', signal => $sig );
        AAPP::Loop::Runner::stop( $active_handle, grace => 5 ) if $active_handle;
        $active_proxy->stop() if $active_proxy;
    };
    local $SIG{INT}  = sub { $on_signal->('INT') };
    local $SIG{TERM} = sub { $on_signal->('TERM') };

    my $processed         = 0;
    my $consecutive_fails = 0;
    my $any_bad           = 0;
    my $stop_issues       = 0;
    my $stop_plans        = 0;
    my $quota_stopped_reason;
    my $early_reason;

    # Queue processing loop: each iteration enforces limits, pause state and quota
    # before invoking _run_item(). Remaining items after a quota stop or limit are
    # recorded explicitly as 'not started' so the summary accounts for the full queue.
    for my $entry (@$queue) {
        last if $stop_code;
        if ( $entry->{type} eq 'issue' && $stop_issues ) {
            my $reason = 'earlier issue left open; skipping remaining issues';
            $state->event( 'item_skip', id => $entry->{id}, reason => $reason );
            $state->record_summary( {
                id      => $entry->{id},
                outcome => 'skipped',
                rounds  => 0,
                tries   => 0,
                reason  => $reason,
            } );
            next;
        }
        if ( $entry->{type} eq 'plan' && $stop_plans ) {
            my $reason = 'planWorktrees is off and an earlier plan was not archived';
            $state->event( 'item_skip', id => $entry->{id}, reason => $reason );
            $state->record_summary( {
                id      => $entry->{id},
                outcome => 'not started',
                rounds  => 0,
                tries   => 0,
                reason  => $reason,
            } );
            next;
        }
        if ( defined $quota_stopped_reason ) {
            $state->event( 'item_skip', id => $entry->{id}, reason => $quota_stopped_reason );
            $state->record_summary( {
                id      => $entry->{id},
                outcome => 'not started',
                rounds  => 0,
                tries   => 0,
                reason  => $quota_stopped_reason,
            } );
            next;
        }
        if ( $processed >= $max_items ) {
            my $reason = "limit ($max_items) reached";
            $state->event( 'item_skip', id => $entry->{id}, reason => $reason );
            $state->record_summary( {
                id      => $entry->{id},
                outcome => 'not started',
                rounds  => 0,
                tries   => 0,
                reason  => $reason,
            } );
            next;
        }

        if ( _is_paused($repo) ) {
            my $reason = 'repository paused';
            $state->event( 'item_skip', id => $entry->{id}, reason => $reason );
            $state->record_summary( {
                id      => $entry->{id},
                outcome => 'not started',
                rounds  => 0,
                tries   => 0,
                reason  => $reason,
            } );
            $early_reason = $reason;
            last;
        }

        my ( $quota_ok, $quota_reason ) = _check_quota(
            repo       => $repo,
            cfg        => $cfg,
            is_issue   => ( $entry->{type} eq 'issue' ? 1 : 0 ),
            cache      => \%quota_cache,
            warned_ref => \$quota_unknown_warned,
        );
        if ( !$quota_ok ) {
            $quota_stopped_reason = $quota_reason;
            $early_reason         = $quota_reason;
            $state->event( 'item_skip', id => $entry->{id}, reason => $quota_reason );
            $state->record_summary( {
                id      => $entry->{id},
                outcome => 'not started',
                rounds  => 0,
                tries   => 0,
                reason  => $quota_reason,
            } );
            _log("stopping run: $quota_reason");
            next;
        }

    # F47: unnamed queue run must never take over an already-open fix (could belong to another session).
    if ( $entry->{type} eq 'issue' && !$entry->{named} && eval { require AAPP::Issue; 1 } ) {
            my $open_fix = AAPP::Issue::open_mini("$repo/.plans");
            if ( defined $open_fix && $open_fix ne '' ) {
                $stop_issues = 1;
                my $reason = "issue fix (#$open_fix) is already open";
                $state->event( 'item_skip', id => $entry->{id}, reason => $reason );
                $state->record_summary( {
                    id      => $entry->{id},
                    outcome => 'skipped',
                    rounds  => 0,
                    tries   => 0,
                    reason  => $reason,
                } );
                next;
            }
        }
        $processed++;
        my $summary = _run_item(
            repo        => $repo,
            entry       => $entry,
            cfg         => $cfg,
            kit_cfg     => $kit_cfg,
            state       => $state,
            sign_env    => $sign_env,
            test_cmd    => $test_cmd,
            tpl_dir     => $tpl_dir,
            rereview    => $opts->{rereview},
            quota_cache => \%quota_cache,
            libexec     => $libexec,
            kit_base    => $kit_base,
            set_handle  => sub { $active_handle = shift },
            set_proxy   => sub { $active_proxy  = shift },
            is_stopped  => sub { $stop_code || $tamper_stopped },
            on_tamper   => sub { $tamper_stopped = 1; $stop_code ||= 1 },
        );
        $active_handle = undef;
        $state->record_summary($summary);
        $state->event(
            'item_end',
            id      => $entry->{id},
            outcome => $summary->{outcome},
            rounds  => $summary->{rounds},
            tries   => $summary->{tries},
            ( defined $summary->{reason} && $summary->{reason} ne '' ? ( reason => $summary->{reason} ) : () ),
        );

        my $out = $summary->{outcome};
        if ( $out eq 'done' || $out eq 'implemented' || $out eq 'ready-to-close' || $out eq 'skipped' ) {
            $consecutive_fails = 0;
        }
        else {
            $any_bad = 1;
            $consecutive_fails++ if $out eq 'failed';
            last if $out eq 'interrupted';
            if ( $consecutive_fails >= 2 ) {
                _log('stopping run after two consecutive failed items');
                last;
            }
        }
        # F31/F39 stop rules: with planWorktrees off, stop plans after one not archived;
        # an issue left open stops only the remaining issues so `all` still reaches plans.
        if ( $entry->{type} eq 'plan' && $plan_worktrees ne 'on' && $out ne 'done' && $out ne 'skipped' ) {
            _log("stopping plans queue: planWorktrees is off and $entry->{id} ended $out");
            $stop_plans = 1;
        }
        if ( $entry->{type} eq 'issue' && $out ne 'done' && $out ne 'skipped' ) {
            _log("stopping issues queue: $entry->{id} left open ($out)");
            $stop_issues = 1;
        }
    }

    _release_lock($locked);
    my $exit_code = _run_exit_code( $stop_code, $any_bad, $early_reason );
    $state->event( 'run_end', exit_code => $exit_code, ( defined $early_reason ? ( reason => $early_reason ) : () ) );
    print $state->format_summary( config_path => $cfg->{path}, config_sources => $cfg->{sources}, explicit_config => $explicit );

    return $exit_code;
}

# Usage     : my $code = _run_exit_code($stop_code, $any_bad, $early_reason)
# Purpose   : Decides a run's exit code: a signal or tampering first, then a bad item, then an
#             early stop by quota or pause.
# Returns   : $stop_code, 1, 75, or 0.
sub _run_exit_code
{
    my ( $stop_code, $any_bad, $early_reason ) = @_;
    return $stop_code         if $stop_code;
    return 1                  if $any_bad;
    return EXIT_STOPPED_EARLY if defined $early_reason;
    return 0;
}

# Usage     : my $code = AAPP::Loop::cmd_models($opts, $kit_base)
# Purpose   : Queries available models from agy and writes a proposed loop.conf to
#             the external log dir (<log-root>/<repo-id>/loop.conf) without touching system files.
# Returns   : 0 on success, 1 on refusal.
sub cmd_models
{
    my ( $opts, $kit_base ) = @_;
    my $repo = Cwd::getcwd();
    my $cfg;
    my $cfg_path = $opts->{config};
    my ( $cok, $loaded ) = AAPP::Loop::Config::load( $cfg_path, repo => $repo, explicit => defined $cfg_path ? 1 : 0 );
    $cfg = $loaded if $cok;

    my $agent_user  = $cfg->{isolation}{agent_user};
    my $isolated    = ( defined $agent_user && $agent_user ne '' ) ? 1 : 0;
    my $agy_cmd = $cfg ? $cfg->{vendors}{antigravity}{cmd} : 'agy';
    my $agy_res = AAPP::Loop::Runner::run(
        cmd => [ $agy_cmd, 'models' ],
        cwd => $repo,
        ( $isolated ? ( env => AAPP::Loop::Signing::isolated_env(), agent_user => $agent_user ) : () ),
    );
    my $agy_vc  = AAPP::Loop::Vendor::get('antigravity');
    my ( $mok, $agy_models, $merr ) = $agy_vc->parse_models( $agy_res->{stdout} // '' );
    if ( !$mok ) {
        print STDERR "aapp-loop: $merr\n";
        return 1;
    }

    my %agy_set = map { $_ => 1 } @$agy_models;
    my %claude_avail = ( sonnet => 'sonnet', opus => 'opus', haiku => 'haiku' );

    my %available = (
        antigravity => $agy_models,
        claude      => \%claude_avail,
    );

    my $proposed = AAPP::Loop::Config::propose( $cfg, \%available );
    my $repo_id  = AAPP::Loop::Kit::repo_id($repo);
    my $log_root = ( $cfg && $cfg->{logs} && defined $cfg->{logs}{dir} && $cfg->{logs}{dir} ne '' )
        ? $cfg->{logs}{dir}
        : AAPP::Loop::State::default_log_root();
    my $out_dir  = File::Spec->catdir( $log_root, $repo_id );
    File::Path::make_path($out_dir);
    my $out_file = File::Spec->catfile( $out_dir, 'loop.conf' );
    open( my $fh, '>:utf8', $out_file ) or die "write $out_file: $!";
    print {$fh} $proposed;
    close($fh);

    my $dest      = AAPP::Loop::Config::default_path();
    my $repo_dest = AAPP::Loop::Config::repo_config_path($repo);
    print "Available antigravity models:\n";
    print "  - $_\n" for @$agy_models;
    if ($cfg) {
        print "Configured roles:\n";
        for my $role (qw(implementer reviewer)) {
            my $r     = $cfg->{roles}{$role};
            my $ok    = $r->{vendor} eq 'antigravity' ? ( $agy_set{ $r->{model} } ? 1 : 0 ) : 1;
            my $state = $ok ? 'ok' : 'MISSING';
            print "  - $role ($r->{vendor}:$r->{model}): $state\n";
        }
    }
    print "Proposed config written to: $out_file\n";
    print "Install globally:\n  sudo install -o root -g root -m 644 '$out_file' '$dest'\n";
    print "Or for this repo ($repo_id):\n  sudo install -D -o root -g root -m 644 '$out_file' '$repo_dest'\n";
    return 0;
}

# Usage     : my ($ok, $queue, $err) = AAPP::Loop::_collect_queue($repo, $opts, $sign_env)
# Purpose   : Builds the ordered list of items (issues before plans for `all`), reading
#             directly from AAPP::Issue and AAPP::Plan after forgetting cached ledgers (F56).
# Returns   : (1, \@items, undef) on success, or (0, undef, $error) on failure.
sub _collect_queue
{
    my ( $repo, $opts, $sign_env ) = @_;
    my @q;

    require AAPP::Issue;
    require AAPP::Plan;
    AAPP::Issue::forget_ledgers();

    # Issues first when running `all` (§2.1).
    if ( $opts->{mode} eq 'issues' || $opts->{mode} eq 'all' ) {
        if ( $opts->{mode} eq 'issues' && @{ $opts->{ids} } ) {
            push @q, { type => 'issue', id => $_, named => 1 } for @{ $opts->{ids} };
        }
        else {
            for my $id ( AAPP::Issue::queued_blockers() ) {
                push @q, { type => 'issue', id => "#$id", named => 0 } if defined $id && $id ne '';
            }
            for my $id ( AAPP::Issue::queued_work() ) {
                push @q, { type => 'issue', id => "#$id", named => 0 } if defined $id && $id ne '';
            }
        }
    }

    if ( $opts->{mode} eq 'plans' || $opts->{mode} eq 'all' ) {
        if ( $opts->{mode} eq 'plans' && @{ $opts->{ids} } ) {
            push @q, { type => 'plan', id => $_, named => 1 } for @{ $opts->{ids} };
        }
        else {
            for my $entry ( AAPP::Plan::queue_entries() ) {
                next unless ref $entry eq 'HASH' && defined $entry->{id} && $entry->{id} ne '';
                push @q, { type => 'plan', id => $entry->{id}, named => 0 };
            }
        }
    }

    return ( 1, \@q, undef );
}

# Usage     : my $summary = _run_item(%opt)
# Purpose   : Runs one item through start/resume, bounded rounds/tries, request turns,
#             gates A and B, .agents commits, and handoff.
# Returns   : Summary hashref for AAPP::Loop::State::record_summary.
sub _run_item
{
    my (%opt)       = @_;
    my $repo        = $opt{repo};
    my $entry       = $opt{entry};
    my $cfg         = $opt{cfg};
    my $kit_cfg     = $opt{kit_cfg} // {};
    my $state       = $opt{state};
    my $sign_env    = $opt{sign_env};
    my $test_cmd    = $kit_cfg->{test_cmd} // $opt{test_cmd};
    my $tpl_dir     = $opt{tpl_dir};
    my $quota_cache = $opt{quota_cache} // {};
    my $is_issue    = $entry->{type} eq 'issue' ? 1 : 0;
    my $id          = $entry->{id};

    $state->event( 'item_start', id => $id, type => $entry->{type}, ( $opt{rereview} ? ( rereview => JSON::PP::true ) : () ) );

    # Pre-start check: target files in .agents must not already be dirty.
    # Pre-start safety check: if any plan Target File in .agents already has local
    # modifications, skip the item so we never mix or commit someone else's work.
    my @initial_targets;
    my $pre_state;
    if ( !$is_issue ) {
        $pre_state = AAPP::Loop::Item::plan_status_json( $repo, $id, $sign_env );
        if ($pre_state) {
            @initial_targets = map { $_->{path} } grep { ref $_ eq 'HASH' && defined $_->{path} } @{ $pre_state->{targets} // [] };
            my $pre_pf = defined $pre_state->{file} ? File::Spec->catfile( $repo, $pre_state->{file} ) : undef;
            my ($tdirty) = AAPP::Loop::Item::agents_dirty_files( $repo, \@initial_targets, $pre_pf );
            if (@$tdirty) {
                my $reason = 'Target File(s) in .agents already have uncommitted changes: ' . join( ', ', @$tdirty );
                $state->event( 'item_skip', id => $id, reason => $reason );
                return { id => $id, outcome => 'skipped', rounds => 0, tries => 0, reason => $reason };
            }
        }
    }

    # Start/resume handling:
    # - Unnamed queued plans already Implemented or In Development are skipped so we
    #   do not hijack another session's active work.
    # - A named Implemented plan skips `aapp plan start` and jumps straight to Gate A -> review.
    # - A plan already bound in a worktree is resumed by re-running start inside that worktree.
    my $start_cwd           = $repo;
    my $already_implemented = 0;
    my $start_res           = { exit_code => 0, stdout => '', stderr => '' };

    if ( !$is_issue && $pre_state ) {
        my $pre_pf = defined $pre_state->{file} ? File::Spec->catfile( $repo, $pre_state->{file} ) : undef;
        my $sname  = defined $pre_pf ? AAPP::Loop::Item::plan_status_slug($pre_pf) : AAPP::Loop::Item::normalize_status( $pre_state->{status} // '' );
        if ( !$entry->{named} && ( $sname eq 'implemented' || $sname eq 'in development' || $sname eq 'in-development' ) ) {
            my $reason = "already $sname (unnamed queued plan skipped)";
            $state->event( 'item_skip', id => $id, reason => $reason );
            return { id => $id, outcome => 'skipped', rounds => 0, tries => 0, reason => $reason };
        }
        if ( $sname eq 'implemented' ) {
            $already_implemented = 1;
        }
        elsif ( $sname eq 'blocked' ) {
            my $reason = 'plan is BLOCKED';
            $state->event( 'item_skip', id => $id, reason => $reason );
            return { id => $id, outcome => 'skipped', rounds => 0, tries => 0, reason => $reason };
        }
    }

    if ( !$already_implemented ) {
        $start_res = $is_issue
            ? AAPP::Loop::Item::aapp_cmd( $start_cwd, $sign_env, 'issue', 'fix', $id )
            : AAPP::Loop::Item::aapp_cmd( $start_cwd, $sign_env, 'plan', 'start', $id );

        if ( $start_res->{exit_code} != 0 ) {
            my $err_out = ( $start_res->{stderr} // '' ) . "\n" . ( $start_res->{stdout} // '' );
            if ( $err_out =~ /already bound in worktree '([^']+)'/ && -d $1 ) {
                $start_cwd = $1;
                $start_res = $is_issue
                    ? AAPP::Loop::Item::aapp_cmd( $start_cwd, $sign_env, 'issue', 'fix', $id )
                    : AAPP::Loop::Item::aapp_cmd( $start_cwd, $sign_env, 'plan', 'start', $id );
            }
        }

        if ( $start_res->{exit_code} != 0 ) {
            my $reason = $start_res->{stderr} || $start_res->{stdout} || 'start refused';
            $reason =~ s/^\s+|\s+$//g;
            $state->event( 'item_skip', id => $id, reason => $reason );
            return { id => $id, outcome => 'skipped', rounds => 0, tries => 0, reason => $reason };
        }
    }

    my $max_rounds        = $cfg->{limits}{max_rounds};
    my $max_tries         = $cfg->{limits}{max_tries};
    my $max_request_turns = $cfg->{limits}{max_request_turns};
    my $retry_wait        = $cfg->{limits}{retry_wait};
    my $saved             = $state->load_item($id) // {};
    my $round             = $saved->{round} // 1;
    my $request_turns     = $saved->{request_turns} // 0;
    my $last_reviewed     = $saved->{last_reviewed} // '';
    my $total_tries       = 0;
    my @design_notes;
    my @agents_commits;
    my $last_raw;
    my $plan_file = ( !$is_issue && $pre_state && $pre_state->{file} ) ? File::Spec->catfile( $repo, $pre_state->{file} ) : undef;
    my ( $worktree, $wt_err );
    if ( $start_cwd ne $repo ) {
        $worktree = $start_cwd;
    }
    else {
        ( $worktree, $wt_err ) = _resolve_item_worktree( $repo, $id, $is_issue, $start_res, $plan_file );
    }
    if ( !defined $worktree ) {
        my $reason = $wt_err || 'item worktree could not be resolved';
        $state->event( 'item_skip', id => $id, reason => $reason );
        return { id => $id, outcome => 'skipped', rounds => 0, tries => 0, reason => $reason };
    }

    # Snapshot base commits for diffing and Gate A. For resumed plans, prefer the saved
    # state or AAPP::Doc::Plan->base() so earlier commits stay inside the reviewer diff.
    my $base_commit = $saved->{base_commit} || _resolve_base_commit( $repo, $worktree, $pre_state, $is_issue );
    my $agents_base = $saved->{agents_base} || _git_rev_parse( File::Spec->catdir( $repo, '.agents' ), 'HEAD' );

    my @item_allow = @{ $cfg->{commands}{allow} };
    if ($is_issue) {
        my $clean_num = $id;
        $clean_num =~ s/^#//;
        push @item_allow, "aapp issue fix $clean_num file";
    }

    _log("item $id: start ($entry->{type}, worktree=$worktree)");
    my $feedback  = $saved->{feedback};
    my $last_error = '';
    my ( $issue_symptom, $issue_files, $issue_notes, $issue_has_notes ) = ( '', [], '', 0 );
    if ($is_issue) {
        ( $issue_symptom, $issue_files, $issue_notes, $issue_has_notes ) = _load_issue_info( $repo, $id, $sign_env, $cfg->{issues}{send_notes} );
    }

    # On resume (§2.10), skip straight to pending amendment requests (plans) or
    # straight to Gate A -> review (issues that already have a clean committed fix).
    my $skip_to_request = 0;
    if ( !$is_issue && keys %$saved ) {
        my $pre_amend = AAPP::Loop::Item::amend_status_json( $worktree, $id, $sign_env );
        if ( ref $pre_amend eq 'HASH' && ref $pre_amend->{requests} eq 'ARRAY' ) {
            $skip_to_request = 1 if grep { lc( $_->{state} // '' ) eq 'pending' } @{ $pre_amend->{requests} };
        }
    }
    elsif ( $is_issue && keys %$saved && defined $base_commit && $base_commit ne '' ) {
        my $st = AAPP::Loop::Runner::run( cmd => [ 'git', 'status', '--porcelain' ], cwd => $worktree );
        my $df = AAPP::Loop::Runner::run( cmd => [ 'git', 'diff', "$base_commit..HEAD" ], cwd => $worktree );
        if ( $st->{exit_code} == 0 && ( $st->{stdout} // '' ) !~ /\S/ && ( $df->{stdout} // '' ) =~ /\S/ ) {
            $already_implemented = 1;
        }
    }

    # Bounded round loop (1 .. max_rounds):
    # Each round runs implementer -> request turn (if any, no round cost) -> AGENTS READY
    # -> Gate A -> reviewer -> Gate B. Round 2 runs only when round 1 leaves findings or
    # fails Gate A.
    for ( ; $round <= $max_rounds; $round++ ) {
        last if $opt{is_stopped}->();

        # Implementer turn with retries (skipped on resume when already implemented or request pending).
        my $impl_ok   = ( $already_implemented || $skip_to_request ) ? 1 : 0;
        my $impl_text = '';
        $already_implemented = 0;
        $skip_to_request     = 0;

        for my $try ( 1 .. ( $impl_ok ? 0 : $max_tries ) ) {
            last if $opt{is_stopped}->();
            $total_tries++;

            # Test signature before each turn (§2.14).
            my ( $sig_ok, $sig_err ) = AAPP::Loop::Signing::test_signature( repo => $worktree, env => $sign_env );
            if ( !$sig_ok ) {
                $state->save_item( $id, { round => $round, tries => $total_tries, request_turns => $request_turns, last_reviewed => $last_reviewed, base_commit => $base_commit, agents_base => $agents_base, feedback => $feedback } );
                return _finish_summary( $repo, \@initial_targets, { id => $id, outcome => 'interrupted', rounds => $round, tries => $total_tries, reason => $sig_err, agents_commits => \@agents_commits } , $plan_file );
            }

            my $cur_pstate = $is_issue ? undef : AAPP::Loop::Item::plan_status_json( $worktree, $id, $sign_env );
            my @open_findings;
            if ( $cur_pstate && ref $cur_pstate->{review} eq 'HASH' && ref $cur_pstate->{review}{findings} eq 'ARRAY' ) {
                @open_findings = map {
                    ref $_ eq 'HASH' ? ( ( $_->{id} // 'F?' ) . ': ' . ( $_->{text} // '' ) . ' [' . ( $_->{state} // '' ) . ']' ) : "$_"
                } @{ $cur_pstate->{review}{findings} };
            }
            my ( undef, undef, $first_open ) = $plan_file ? AAPP::Loop::Item::plan_tasks($plan_file) : ( 0, 0, undef );
            my $role_cfg = $cfg->{roles}{implementer};
            my $vc       = AAPP::Loop::Vendor::get( $role_cfg->{vendor} );
            my $prompt   = AAPP::Loop::Item::implementer_prompt(
                templates_dir => $tpl_dir,
                is_issue      => $is_issue,
                id            => $id,
                round         => $round,
                first_open    => $first_open,
                allow         => \@item_allow,
                feedback      => $feedback,
                symptom       => $issue_symptom,
                issue_files   => $issue_files,
                notes         => $issue_notes,
                send_notes    => $cfg->{issues}{send_notes},
                findings      => \@open_findings,
                kit_settings  => $kit_cfg,
            );
            my $agent_user  = $cfg->{isolation}{agent_user};
            my $agent_group = $cfg->{isolation}{agent_group};
            my $isolated    = ( defined $agent_user && $agent_user ne '' ) ? 1 : 0;
            my $sign_proxy;
            my $env;
            my $iso_hook_env = _iso_hook_env( $repo, $opt{kit_base} );
            if ($isolated) {
                if ( keys %$sign_env ) {
                    require AAPP::Loop::SignProxy;
                    my ( $done_cnt, $total_cnt ) = $plan_file ? AAPP::Loop::Item::plan_tasks($plan_file) : ( 0, 0 );
                    my $open_cnt = $total_cnt > $done_cnt ? ( $total_cnt - $done_cnt ) : 0;
                    my $cap = $cfg->{isolation}{max_signs_per_turn}
                        // AAPP::Loop::SignProxy::default_max_signs( $open_cnt, $is_issue );
                    my $fmt = $cfg->{signing}{format} // 'ssh';
                    $sign_proxy = AAPP::Loop::SignProxy::start(
                        format    => $fmt,
                        sign_env  => $sign_env,
                        libexec   => $opt{libexec},
                        max_signs => $cap,
                        group     => $agent_group,
                    );
                    $opt{set_proxy}->($sign_proxy) if $opt{set_proxy};
                    $env = {
                        %$iso_hook_env,
                        %{ AAPP::Loop::Signing::proxy_env( format => $fmt, socket_path => $sign_proxy->socket_path(), libexec => $opt{libexec} ) },
                        AAPP_AGENT_NAME   => $role_cfg->{vendor},
                        AAPP_AGENT_VENDOR => $role_cfg->{vendor},
                        AAPP_AGENT_MODEL  => $role_cfg->{model},
                    };
                }
                else {
                    $env = {
                        %$iso_hook_env,
                        %{ AAPP::Loop::Signing::isolated_env() },
                        AAPP_AGENT_NAME   => $role_cfg->{vendor},
                        AAPP_AGENT_VENDOR => $role_cfg->{vendor},
                        AAPP_AGENT_MODEL  => $role_cfg->{model},
                    };
                }
            }
            else {
                $env = {
                    %$sign_env,
                    AAPP_AGENT_NAME   => $role_cfg->{vendor},
                    AAPP_AGENT_VENDOR => $role_cfg->{vendor},
                    AAPP_AGENT_MODEL  => $role_cfg->{model},
                };
            }

            my $settings_file;
            my $cmd = _build_vendor_cmd( $vc, $cfg, 'implementer', $repo, \$settings_file, undef, \@item_allow );
            $state->event( 'turn_start', id => $id, role => 'implementer', vendor => $role_cfg->{vendor}, model => $role_cfg->{model}, round => $round, try => $try );
            _log("item $id r$round implementer try $try/$max_tries ($role_cfg->{vendor}:$role_cfg->{model})");

            my %closed_tasks;
            my $last_done = 0;
            if ($plan_file) {
                require AAPP::Doc::Plan;
                require AAPP::Constants;
                my ( $trc, $tdoc ) = AAPP::Doc::Plan->plan_read($plan_file);
                if ( defined $trc && $trc == AAPP::Constants::RETURN_OK() && ref $tdoc ) {
                    for my $b ( AAPP::Doc::Plan::task_boxes($tdoc) ) {
                        if ( $b->{closed} ) {
                            $closed_tasks{ $b->{n} // '' } = 1;
                            $last_done++;
                        }
                    }
                }
            }
            my $last_task_ts  = time();
            my $last_activity = 'starting';
            my $on_line = sub {
                my ($ln) = @_;
                my $ev = $vc->parse_event($ln);
                if ( ref $ev eq 'HASH' ) {
                    my $k = $ev->{event} // $ev->{type} // '';
                    $last_activity = $ev->{step_update}{tool_name} // $k if $k ne '';
                }
            };
            my $t0      = time();
            my $last_hb = $t0;
            my $on_tick = sub {
                my $now = time();
                if ($plan_file) {
                    require AAPP::Doc::Plan;
                    require AAPP::Constants;
                    my ( $trc, $tdoc ) = AAPP::Doc::Plan->plan_read($plan_file);
                    if ( defined $trc && $trc == AAPP::Constants::RETURN_OK() && ref $tdoc ) {
                        my @boxes = AAPP::Doc::Plan::task_boxes($tdoc);
                        my $total = scalar(@boxes);
                        my $done  = scalar( grep { $_->{closed} } @boxes );
                        if ( $done > $last_done ) {
                            my $dt = $now - $last_task_ts;
                            for my $b (@boxes) {
                                my $tid = $b->{n} // '';
                                next unless $b->{closed} && !$closed_tasks{$tid};
                                $closed_tasks{$tid} = 1;
                                $state->event( 'task_done', id => $id, task => ( $tid ne '' ? $tid : $done ), done => $done, total => $total, elapsed_s => $dt );
                            }
                            _log("item $id r$round progress: $done/$total tasks done (last=${last_activity})");
                            $last_done    = $done;
                            $last_task_ts = $now;
                            $last_hb      = $now;
                        }
                    }
                }
                if ( $now - $last_hb >= 10 ) {
                    my $elapsed = $now - $t0;
                    _log("item $id r$round implementer try $try: still running (${elapsed}s, last=$last_activity)");
                    $last_hb = $now;
                }
            };

            my $pre_cfg_hash;
            if ($isolated) {
                my ( $hok, $hash, $herr ) = hash_git_config( $repo, $worktree );
                if ( !$hok ) {
                    $sign_proxy->stop() if $sign_proxy;
                    $opt{set_proxy}->(undef) if $sign_proxy && $opt{set_proxy};
                    _cleanup_settings($settings_file);
                    $state->event( 'config_tamper', id => $id, role => 'implementer', error => $herr );
                    print STDERR "aapp-loop: .git/config changed during agent turn; stopping run\n";
                    $opt{on_tamper}->() if $opt{on_tamper};
                    return { id => $id, outcome => 'interrupted', rounds => $round, tries => $total_tries, reason => $herr, agents_commits => \@agents_commits };
                }
                $pre_cfg_hash = $hash;
            }

            my $h = AAPP::Loop::Runner::start( cmd => $cmd, cwd => $worktree, env => $env, stdin => $prompt, ( $isolated ? ( agent_user => $agent_user ) : () ) );
            $opt{set_handle}->($h);
            my $run_res = AAPP::Loop::Runner::wait( $h, on_line => $on_line, on_tick => $on_tick );
            $opt{set_handle}->(undef);
            if ($sign_proxy) {
                $sign_proxy->stop();
                $opt{set_proxy}->(undef) if $opt{set_proxy};
            }
            my $dur = time() - $t0;
            _cleanup_settings($settings_file);

            $last_raw = $state->save_turn_output( $id, $round, 'implementer', $try, $run_res->{stdout} . "\n" . $run_res->{stderr} );
            if ($isolated) {
                my ( $vok, $verr ) = _verify_git_config( $repo, $worktree, $pre_cfg_hash, $state, $id, 'implementer' );
                if ( !$vok ) {
                    $opt{on_tamper}->() if $opt{on_tamper};
                    return { id => $id, outcome => 'interrupted', rounds => $round, tries => $total_tries, reason => $verr, raw_output => $last_raw, agents_commits => \@agents_commits };
                }
            }
            if ( $opt{is_stopped}->() ) {
                $state->save_item( $id, { round => $round, tries => $total_tries, request_turns => $request_turns, last_reviewed => $last_reviewed, base_commit => $base_commit, agents_base => $agents_base, feedback => $feedback } );
                return _finish_summary( $repo, \@initial_targets, { id => $id, outcome => 'interrupted', rounds => $round, tries => $total_tries, raw_output => $last_raw, agents_commits => \@agents_commits } , $plan_file );
            }

            my $parsed = $vc->parse_result(%$run_res);
            $quota_cache->{ $role_cfg->{vendor} } = $parsed->{quota} if ref $parsed->{quota} eq 'HASH';
            $state->event(
                'turn_end',
                id         => $id,
                role       => 'implementer',
                vendor     => $role_cfg->{vendor},
                model      => ( $parsed->{model} || $role_cfg->{model} ),
                round      => $round,
                try        => $try,
                exit_code  => $run_res->{exit_code},
                duration_s => $dur,
                tokens     => $parsed->{tokens} // 0,
                ok         => $parsed->{ok} ? JSON::PP::true : JSON::PP::false,
                ( !$parsed->{ok}                                             ? ( error  => $parsed->{error} )  : () ),
                ( ref $parsed->{denied} eq 'ARRAY' && @{ $parsed->{denied} } ? ( denied => $parsed->{denied} ) : () ),
                log_path => $last_raw,
            );

            if ( $parsed->{account_error} ) {
                _log("item $id r$round implementer try $try: account error: $parsed->{error} (log=$last_raw)");
                $state->save_item( $id, { round => $round, tries => $total_tries, request_turns => $request_turns, last_reviewed => $last_reviewed, base_commit => $base_commit, agents_base => $agents_base, feedback => $feedback } );
                return _finish_summary( $repo, \@initial_targets, { id => $id, outcome => 'interrupted', rounds => $round, tries => $total_tries, reason => $parsed->{error}, raw_output => $last_raw, agents_commits => \@agents_commits } , $plan_file );
            }
            if ( $parsed->{ok} ) {
                _log( "item $id r$round implementer try $try: ok (${dur}s, tokens=" . ( $parsed->{tokens} // 0 ) . ')' );
                $impl_ok   = 1;
                $impl_text = $parsed->{text} // '';
                last;
            }
            $last_error = $parsed->{error} || "exit $run_res->{exit_code}";
            _log("item $id r$round implementer try $try: failed (${dur}s): $last_error (log=$last_raw)");
            if ( $try < $max_tries ) {
                if ( ref $parsed->{denied} eq 'ARRAY' && @{ $parsed->{denied} } ) {
                    my $denied_str = join( ', ', @{ $parsed->{denied} } );
                    $feedback = "Your previous try ended because the following action(s) are NOT allowed: $denied_str. "
                        . 'Do NOT run them again — use your built-in file tools or only the allowed commands listed above.';
                }
                $state->event( 'turn_retry', id => $id, role => 'implementer', round => $round, try => $try, wait_s => $retry_wait, error => $last_error );
                _log("item $id r$round implementer: retrying in ${retry_wait}s...") if $retry_wait > 0;
                sleep($retry_wait)                                                  if $retry_wait > 0;
            }
        }

        if ( !$impl_ok ) {
            my $reason = $last_error ne '' ? "implementer tries exhausted: $last_error" : 'implementer tries exhausted';
            return _finish_summary( $repo, \@initial_targets, { id => $id, outcome => 'failed', rounds => $round, tries => $total_tries, reason => $reason, raw_output => $last_raw, agents_commits => \@agents_commits } , $plan_file );
        }

        if ( my $np = AAPP::Loop::Item::parse_needs_person($impl_text) ) {
            $state->save_item( $id, { round => $round, tries => $total_tries, request_turns => $request_turns, last_reviewed => $last_reviewed, base_commit => $base_commit, agents_base => $agents_base, feedback => $feedback } );
            return _finish_summary( $repo, \@initial_targets, { id => $id, outcome => 'blocked', rounds => $round, tries => $total_tries, reason => "NEEDS PERSON: $np", agents_commits => \@agents_commits, has_notes => $issue_has_notes } , $plan_file );
        }

        # Check if plan was blocked by a hotfix (§2.9).
        my $pstate = $is_issue ? undef : AAPP::Loop::Item::plan_status_json( $worktree, $id, $sign_env );
        my $cur_status = $is_issue ? '' : ( defined $plan_file ? AAPP::Loop::Item::plan_status_slug($plan_file) : AAPP::Loop::Item::normalize_status( ( $pstate // {} )->{status} // '' ) );
        if ( $pstate && $cur_status eq 'blocked' ) {
            $state->save_item( $id, { round => $round, tries => $total_tries, request_turns => $request_turns, last_reviewed => $last_reviewed, base_commit => $base_commit, agents_base => $agents_base, feedback => $feedback } );
            return _finish_summary( $repo, \@initial_targets, { id => $id, outcome => 'blocked', rounds => $round, tries => $total_tries, reason => 'plan is BLOCKED by hotfix', agents_commits => \@agents_commits } , $plan_file );
        }

        # Pending amendment requests are decided by the reviewer role in a dedicated
        # request turn. All pending requests from the same turn are batched together and
        # do not consume a round ($round--), bounded per item by max_request_turns.
        my $astate = $is_issue ? undef : AAPP::Loop::Item::amend_status_json( $worktree, $id, $sign_env );
        if ( !$is_issue && ref $astate eq 'HASH' && ref $astate->{requests} eq 'ARRAY' ) {
            my @pending = grep { lc( $_->{state} // '' ) eq 'pending' } @{ $astate->{requests} };
            if (@pending) {
                $request_turns++;
                if ( $request_turns > $max_request_turns ) {
                    return _finish_summary( $repo, \@initial_targets, { id => $id, outcome => 'failed', rounds => $round, tries => $total_tries, reason => "max_request_turns ($max_request_turns) reached", agents_commits => \@agents_commits } , $plan_file );
                }
                my @heading = grep { defined $_->{heading} && $_->{heading} ne '' } @pending;
                if (@heading) {
                    $state->save_item( $id, { round => $round, tries => $total_tries, request_turns => $request_turns, last_reviewed => $last_reviewed, base_commit => $base_commit, agents_base => $agents_base, feedback => $feedback } );
                    return _finish_summary( $repo, \@initial_targets, { id => $id, outcome => 'blocked', rounds => $round, tries => $total_tries, reason => 'heading amendment request requires a person', agents_commits => \@agents_commits } , $plan_file );
                }
                my ( $rq_ok, $rq_err, $rq_interrupted, $rq_refusals, $rq_tamper ) = _run_request_turn(
                    repo        => $repo,
                    worktree    => $worktree,
                    id          => $id,
                    round       => $round,
                    pending     => \@pending,
                    cfg         => $cfg,
                    state       => $state,
                    sign_env    => $sign_env,
                    tpl_dir     => $tpl_dir,
                    plan_file   => $plan_file,
                    base_commit => $base_commit,
                    kit_base    => $opt{kit_base},
                    tries_ref   => \$total_tries,
                    set_handle  => $opt{set_handle},
                    is_stopped  => $opt{is_stopped},
                    on_tamper   => $opt{on_tamper},
                );
                if ($rq_tamper) {
                    return { id => $id, outcome => 'interrupted', rounds => $round, tries => $total_tries, reason => $rq_err, agents_commits => \@agents_commits, has_notes => $issue_has_notes };
                }
                if ( $opt{is_stopped}->() || $rq_interrupted ) {
                    $state->save_item( $id, { round => $round, tries => $total_tries, request_turns => $request_turns, last_reviewed => $last_reviewed, base_commit => $base_commit, agents_base => $agents_base, feedback => $feedback } );
                    return _finish_summary( $repo, \@initial_targets, { id => $id, outcome => 'interrupted', rounds => $round, tries => $total_tries, reason => $rq_err, agents_commits => \@agents_commits, has_notes => $issue_has_notes }, $plan_file );
                }
                if ( !$rq_ok ) {
                    return _finish_summary( $repo, \@initial_targets, { id => $id, outcome => 'failed', rounds => $round, tries => $total_tries, reason => $rq_err, agents_commits => \@agents_commits, has_notes => $issue_has_notes }, $plan_file );
                }
                $feedback = "Amendment request(s) decided. Check 'aapp amend status $id' and continue.";
                if ( ref $rq_refusals eq 'ARRAY' && @$rq_refusals ) {
                    $feedback .= "\n" . join( "\n", @$rq_refusals );
                }
                $round--; # Request turn consumes no round (§2.9).
                next;
            }
        }

        # Handle AGENTS READY commits (§2.15).
        my $agents_commit_err;
        my @ready_labels = AAPP::Loop::Item::parse_agents_ready($impl_text);
        if ( !$is_issue && @ready_labels ) {
            my @tpaths = map { $_->{path} } grep { ref $_ eq 'HASH' && defined $_->{path} } @{ ( $pstate // {} )->{targets} // [] };
            my ( $aok, $committed, $other, $aerr ) = AAPP::Loop::Item::commit_agents_ready(
                repo      => $repo,
                id        => $id,
                title     => ( ( $pstate // {} )->{title} // $id ),
                targets   => \@tpaths,
                plan_file => $plan_file,
                env       => $sign_env,
            );
            if ($aok) {
                push @agents_commits, @$committed;
                $state->event( 'agents_commit', id => $id, files => $committed, labels => \@ready_labels, other_dirty => $other );
                _log( "item $id r$round agents commit: " . join( ', ', @$committed ) );

                my @task_labels    = grep { /^\d+\.\d+$/ } @ready_labels;
                my @finding_labels = grep { /^F\d+$/ } @ready_labels;
                if ( @task_labels && $plan_file ) {
                    my ( $tok2, $ticked, $terr2 ) = AAPP::Loop::Item::tick_plan_tasks( $plan_file, \@task_labels );
                    if ($tok2) {
                        AAPP::Loop::Item::aapp_cmd( $worktree, $sign_env, 'plan', 'commit', $id, 'task ' . join( ', ', @$ticked ) . ' done' );
                    }
                    else {
                        $agents_commit_err = $terr2;
                    }
                }
                for my $lbl (@finding_labels) {
                    AAPP::Loop::Item::aapp_cmd( $worktree, $sign_env, 'review', 'fix', 'done', $id, $lbl );
                }
                $pstate = AAPP::Loop::Item::plan_status_json( $worktree, $id, $sign_env );
            }
            else {
                $agents_commit_err = $aerr;
                _log("item $id r$round agents commit failed: $aerr");
            }
        }

        # Gate A is the loop's own mechanical verification (never trusts agent claims):
        # recorded commit, clean worktree, clean .agents targets, Implemented status,
        # no pending/unused approved requests, non-empty diff, and passing test command.
        my $commit = _git_rev_parse( $worktree, 'HEAD' );
        my @cur_targets = $pstate ? map { $_->{path} } grep { ref $_ eq 'HASH' && defined $_->{path} } @{ $pstate->{targets} // [] } : @initial_targets;
        my ($agents_target_dirty) = $is_issue ? ( [] ) : AAPP::Loop::Item::agents_dirty_files( $repo, \@cur_targets, $plan_file );

        my $ga_agent_user = $cfg->{isolation}{agent_user};
        my $ga_isolated   = ( defined $ga_agent_user && $ga_agent_user ne '' ) ? 1 : 0;
        my $ga_test_env   = $ga_isolated
            ? { %{ _iso_hook_env( $repo, $opt{kit_base} ) }, %{ AAPP::Loop::Signing::isolated_env() } }
            : undef;

        my $ga = AAPP::Loop::Item::check_gate_a(
            worktree            => $worktree,
            is_issue            => $is_issue,
            test_cmd            => $test_cmd,
            commit              => $commit,
            base_commit         => ( $is_issue ? $base_commit : undef ),
            plan_file           => $plan_file,
            plan_state          => $pstate,
            amend_state         => $astate,
            agents_target_dirty => $agents_target_dirty,
            ( $ga_isolated ? ( agent_user => $ga_agent_user, test_env => $ga_test_env ) : () ),
        );
        if ( defined $agents_commit_err ) {
            unshift @{ $ga->{reasons} }, $agents_commit_err;
            $ga->{ok} = 0;
        }
        my $check_diff = AAPP::Loop::Runner::run( cmd => [ 'git', 'diff', "$base_commit..HEAD" ], cwd => $worktree );
        if ( $ga->{ok} && ( $check_diff->{stdout} // '' ) !~ /\S/ ) {
            push @{ $ga->{reasons} }, 'empty diff from base commit';
            $ga->{ok} = 0;
        }
        $state->event( 'gate_check', id => $id, gate => 'A', round => $round, ok => $ga->{ok} ? JSON::PP::true : JSON::PP::false, ( !$ga->{ok} ? ( reasons => $ga->{reasons} ) : () ) );
        _log( "item $id r$round gate A: " . ( $ga->{ok} ? 'ok' : 'failed: ' . join( '; ', @{ $ga->{reasons} } ) ) );

        if ( !$ga->{ok} ) {
            $feedback = join( "\n", @{ $ga->{reasons} }, $ga->{test_output} );
            next if $round < $max_rounds;
            return _finish_summary( $repo, \@cur_targets, { id => $id, outcome => 'failed', rounds => $round, tries => $total_tries, reason => join( '; ', @{ $ga->{reasons} } ), agents_commits => \@agents_commits } , $plan_file );
        }

        # Skip re-reviewing a commit that already passed Gate B clean unless `rereview` is requested.
        if ( !$opt{rereview} && defined $last_reviewed && $last_reviewed ne '' && $commit eq $last_reviewed ) {
            my $short   = substr( $commit, 0, 7 );
            my $outcome = $is_issue ? 'ready-to-close'       : 'implemented';
            my $next    = $is_issue ? "aapp issue close $id" : "aapp done $id";
            my $reason  = "already reviewed clean at $short (pass 'rereview' for another review)";
            _log("item $id r$round: skipping reviewer ($reason)");
            return _finish_summary( $repo, \@cur_targets, { id => $id, outcome => $outcome, rounds => $round, tries => $total_tries, reason => $reason, agents_commits => \@agents_commits, has_notes => $issue_has_notes, next => $next }, $plan_file );
        }

        # Reviewer turn with retries.
        my $verdict;
        for my $try ( 1 .. $max_tries ) {
            last if $opt{is_stopped}->();
            $total_tries++;

            my ( $sig_ok, $sig_err ) = AAPP::Loop::Signing::test_signature( repo => $worktree, env => $sign_env );
            if ( !$sig_ok ) {
                $state->save_item( $id, { round => $round, tries => $total_tries, request_turns => $request_turns, last_reviewed => $last_reviewed, base_commit => $base_commit, agents_base => $agents_base, feedback => $feedback } );
                return _finish_summary( $repo, \@cur_targets, { id => $id, outcome => 'interrupted', rounds => $round, tries => $total_tries, reason => $sig_err, agents_commits => \@agents_commits } , $plan_file );
            }

            my $role_cfg = $cfg->{roles}{reviewer};
            my $vc       = AAPP::Loop::Vendor::get( $role_cfg->{vendor} );
            my $diff_res = AAPP::Loop::Runner::run( cmd => [ 'git', 'diff', "$base_commit..HEAD" ], cwd => $worktree );
            my $adiff_res = $agents_base ? AAPP::Loop::Runner::run( cmd => [ 'git', 'diff', "$agents_base..HEAD" ], cwd => File::Spec->catdir( $repo, '.agents' ) ) : { stdout => '' };
            my ( $rev_ctx, @rev_findings, @rev_deviations );
            if ($is_issue) {
                my @cl = ("Issue $id: $issue_symptom");
                push @cl, 'Files: ' . join( ', ', @$issue_files ) if @$issue_files;
                $rev_ctx = join( "\n", @cl );
                # F48, F56: pass round 1 findings from fix-<num>.md using AAPP::Doc::Plan::finding_parse.
                my $fp = AAPP::Loop::Item::issue_findings_path( $repo, $id );
                if ( -f $fp && open( my $ffh, '<:utf8', $fp ) ) {
                    require AAPP::Doc::Plan;
                    while ( my $ln = <$ffh> ) {
                        chomp $ln;
                        my $f = AAPP::Doc::Plan::finding_parse($ln);
                        push @rev_findings, "F$f->{n} ($f->{state})" . ( $f->{path} ? " `$f->{path}`" : '' ) . ": $f->{text}" if $f;
                    }
                    close($ffh);
                }
            }
            else {
                $rev_ctx = $plan_file ? AAPP::Loop::Item::extract_plan_context($plan_file) : '';
                if ( $plan_file && eval { require AAPP::Review; 1 } ) {
                    for my $f ( AAPP::Review::findings($plan_file) ) {
                        push @rev_findings, "F$f->{n} ($f->{state})" . ( $f->{path} ? " `$f->{path}`" : '' ) . ": $f->{text}";
                    }
                }
                if ( $plan_file && eval { require AAPP::Doc::Plan; require AAPP::Amend; require AAPP::Constants; 1 } ) {
                    my ( $prc, $pdoc ) = AAPP::Doc::Plan->plan_read($plan_file);
                    if ( defined $prc && $prc == AAPP::Constants::RETURN_OK() && ref $pdoc ) {
                        for my $d ( AAPP::Amend::deviations($pdoc) ) {
                            # F51: skip withdrawn deviations (state is '' while in force).
                            next if ( $d->{state} // '' ) ne '';
                            push @rev_deviations, "DEV-$d->{n}" . ( $d->{path} ? " `$d->{path}`" : '' ) . ": $d->{why}";
                        }
                    }
                }
            }
            my $prompt = AAPP::Loop::Item::reviewer_prompt(
                templates_dir => $tpl_dir,
                task          => 'review',
                id            => $id,
                plan_file     => $plan_file,
                commit        => $commit,
                test_output   => $ga->{test_output},
                diff          => $diff_res->{stdout} // '',
                agents_diff   => $adiff_res->{stdout} // '',
                context       => $rev_ctx,
                findings      => \@rev_findings,
                deviations    => \@rev_deviations,
            );
            my $agent_user = $cfg->{isolation}{agent_user};
            my $isolated   = ( defined $agent_user && $agent_user ne '' ) ? 1 : 0;
            # Reviewer turns never commit or receive a signing socket.
            my $env = {
                %{ $isolated ? _iso_hook_env( $repo, $opt{kit_base} ) : {} },
                %{ $isolated ? AAPP::Loop::Signing::isolated_env() : {} },
                AAPP_AGENT_NAME   => $role_cfg->{vendor},
                AAPP_AGENT_VENDOR => $role_cfg->{vendor},
                AAPP_AGENT_MODEL  => $role_cfg->{model},
            };

            my $settings_file;
            my $cmd = _build_vendor_cmd( $vc, $cfg, 'reviewer', $repo, \$settings_file, $AAPP::Loop::Item::REVIEW_SCHEMA, [] );
            $state->event( 'turn_start', id => $id, role => 'reviewer', vendor => $role_cfg->{vendor}, model => $role_cfg->{model}, round => $round, try => $try );
            _log("item $id r$round reviewer try $try/$max_tries ($role_cfg->{vendor}:$role_cfg->{model})");
            my $t0            = time();
            my $last_hb       = $t0;
            my $last_activity = 'starting';
            my $on_line       = sub {
                my ($ln) = @_;
                my $ev = $vc->parse_event($ln);
                if ( ref $ev eq 'HASH' ) {
                    my $k = $ev->{event} // $ev->{type} // '';
                    $last_activity = $ev->{step_update}{tool_name} // $k if $k ne '';
                }
            };
            my $on_tick = sub {
                my $now = time();
                if ( $now - $last_hb >= 10 ) {
                    my $elapsed = $now - $t0;
                    _log("item $id r$round reviewer try $try: still running (${elapsed}s, last=$last_activity)");
                    $last_hb = $now;
                }
            };
            my $pre_cfg_hash;
            if ($isolated) {
                my ( $hok, $hash, $herr ) = hash_git_config( $repo, $worktree );
                if ( !$hok ) {
                    _cleanup_settings($settings_file);
                    $state->event( 'config_tamper', id => $id, role => 'reviewer', error => $herr );
                    print STDERR "aapp-loop: .git/config changed during agent turn; stopping run\n";
                    $opt{on_tamper}->() if $opt{on_tamper};
                    return { id => $id, outcome => 'interrupted', rounds => $round, tries => $total_tries, reason => $herr, agents_commits => \@agents_commits };
                }
                $pre_cfg_hash = $hash;
            }
            my $h = AAPP::Loop::Runner::start( cmd => $cmd, cwd => $worktree, env => $env, stdin => $prompt, ( $isolated ? ( agent_user => $agent_user ) : () ) );
            $opt{set_handle}->($h);
            my $run_res = AAPP::Loop::Runner::wait( $h, on_line => $on_line, on_tick => $on_tick );
            $opt{set_handle}->(undef);
            my $dur = time() - $t0;
            _cleanup_settings($settings_file);

            $last_raw = $state->save_turn_output( $id, $round, 'reviewer', $try, $run_res->{stdout} . "\n" . $run_res->{stderr} );
            if ($isolated) {
                my ( $vok, $verr ) = _verify_git_config( $repo, $worktree, $pre_cfg_hash, $state, $id, 'reviewer' );
                if ( !$vok ) {
                    $opt{on_tamper}->() if $opt{on_tamper};
                    return { id => $id, outcome => 'interrupted', rounds => $round, tries => $total_tries, reason => $verr, raw_output => $last_raw, agents_commits => \@agents_commits };
                }
            }
            if ( $opt{is_stopped}->() ) {
                $state->save_item( $id, { round => $round, tries => $total_tries, request_turns => $request_turns, last_reviewed => $last_reviewed, base_commit => $base_commit, agents_base => $agents_base, feedback => $feedback } );
                return _finish_summary( $repo, \@cur_targets, { id => $id, outcome => 'interrupted', rounds => $round, tries => $total_tries, raw_output => $last_raw, agents_commits => \@agents_commits } , $plan_file );
            }

            my $parsed = $vc->parse_result(%$run_res);
            $quota_cache->{ $role_cfg->{vendor} } = $parsed->{quota} if ref $parsed->{quota} eq 'HASH';
            $state->event(
                'turn_end',
                id         => $id,
                role       => 'reviewer',
                vendor     => $role_cfg->{vendor},
                model      => ( $parsed->{model} || $role_cfg->{model} ),
                round      => $round,
                try        => $try,
                exit_code  => $run_res->{exit_code},
                duration_s => $dur,
                tokens     => $parsed->{tokens} // 0,
                ok         => $parsed->{ok} ? JSON::PP::true : JSON::PP::false,
                ( !$parsed->{ok} ? ( error => $parsed->{error} ) : () ),
                log_path => $last_raw,
            );

            if ( $parsed->{account_error} ) {
                _log("item $id r$round reviewer try $try: account error: $parsed->{error} (log=$last_raw)");
                $state->save_item( $id, { round => $round, tries => $total_tries, request_turns => $request_turns, last_reviewed => $last_reviewed, base_commit => $base_commit, agents_base => $agents_base, feedback => $feedback } );
                return _finish_summary( $repo, \@cur_targets, { id => $id, outcome => 'interrupted', rounds => $round, tries => $total_tries, reason => $parsed->{error}, raw_output => $last_raw, agents_commits => \@agents_commits } , $plan_file );
            }

            if ( $parsed->{ok} ) {
                my ( $vok, $vdata, $verr ) = AAPP::Loop::Item::validate_verdict( $parsed->{text}, $commit, $is_issue );
                if ($vok) {
                    _log("item $id r$round reviewer try $try: ok (${dur}s, verdict=$vdata->{verdict})");
                    $verdict       = $vdata;
                    $last_reviewed = $commit;
                    last;
                }
                $last_error = $verr;
                _log("item $id r$round reviewer try $try: invalid verdict: $verr (log=$last_raw)");
                $feedback = $verr;
            }
            else {
                $last_error = $parsed->{error} || "exit $run_res->{exit_code}";
                _log("item $id r$round reviewer try $try: failed (${dur}s): $last_error (log=$last_raw)");
            }
            if ( $try < $max_tries ) {
                $state->event( 'turn_retry', id => $id, role => 'reviewer', round => $round, try => $try, wait_s => $retry_wait, error => $last_error );
                sleep($retry_wait) if $retry_wait > 0;
            }
        }

        if ( !$verdict ) {
            my $reason = $last_error ne '' ? "reviewer tries exhausted: $last_error" : 'reviewer tries exhausted';
            return _finish_summary( $repo, \@cur_targets, { id => $id, outcome => 'failed', rounds => $round, tries => $total_tries, reason => $reason, raw_output => $last_raw, agents_commits => \@agents_commits } , $plan_file );
        }

        push @design_notes, @{ $verdict->{design_notes} // [] };

        my $review_check_ok  = 1;
        my $review_check_err = '';
        if ( !$is_issue ) {
            my $rc = AAPP::Loop::Item::aapp_cmd( $worktree, $sign_env, 'review', 'check', $id );
            $review_check_ok = $rc->{exit_code} == 0 ? 1 : 0;
            if ( !$review_check_ok ) {
                $review_check_err = $rc->{stderr} || $rc->{stdout} || "aapp review check $id exited $rc->{exit_code}";
                $review_check_err =~ s/^\s+|\s+$//g;
            }
        }
        my $gb = AAPP::Loop::Item::gate_b_decision( $verdict, $review_check_ok );
        $state->event( 'gate_check', id => $id, gate => 'B', round => $round, ok => $gb->{ok} ? JSON::PP::true : JSON::PP::false );
        _log( "item $id r$round gate B: " . ( $gb->{ok} ? 'ok' : 'findings=' . scalar( @{ $gb->{open_findings} } ) . ', rejected_declines=' . scalar( @{ $gb->{rejected_declines} } ) ) );

        # Gate B requires a valid verdict for the current commit with no open findings,
        # every decline accepted, and (for plans) `aapp review check` passing. When
        # permitted by repo settings and with no design_notes, land automatically; remove
        # item state only after landing/closing actually exits 0.
        if ( $gb->{ok} ) {
            AAPP::Loop::Item::mark_issue_findings_done( $repo, $id ) if $is_issue;

            my $land = AAPP::Loop::Item::can_land(
                governance         => $kit_cfg->{governance},
                governance_handler => $kit_cfg->{governance_handler},
                integrate          => $kit_cfg->{integrate},
                issue_auto_close   => $kit_cfg->{issue_auto_close},
                is_issue           => $is_issue,
                has_worktree       => ( $worktree ne $repo ? 1 : 0 ),
                design_notes       => \@design_notes,
            );

            if ($land) {
                my $lres = $is_issue
                    ? AAPP::Loop::Item::aapp_cmd( $repo, $sign_env, 'issue', 'close', $id )
                    : AAPP::Loop::Item::aapp_cmd( $repo, $sign_env, 'done', $id );
                $state->event( 'handoff', id => $id, action => ( $is_issue ? 'close' : 'done' ), ok => ( $lres->{exit_code} == 0 ? JSON::PP::true : JSON::PP::false ) );
                if ( $lres->{exit_code} == 0 ) {
                    $state->remove_item($id);
                    return _finish_summary( $repo, \@cur_targets, { id => $id, outcome => 'done', rounds => $round, tries => $total_tries, design_notes => \@design_notes, agents_commits => \@agents_commits, has_notes => $issue_has_notes } , $plan_file );
                }
                my $lerr = $lres->{stderr} || $lres->{stdout} || "exit $lres->{exit_code}";
                $lerr =~ s/^\s+|\s+$//g;
                $state->save_item( $id, { round => $round, tries => $total_tries, request_turns => $request_turns, last_reviewed => $commit, base_commit => $base_commit, agents_base => $agents_base, feedback => undef } );
                my $outcome = $is_issue ? 'ready-to-close'       : 'implemented';
                my $next    = $is_issue ? "aapp issue close $id" : "aapp done $id";
                return _finish_summary( $repo, \@cur_targets, { id => $id, outcome => $outcome, rounds => $round, tries => $total_tries, reason => "handoff refused: $lerr", design_notes => \@design_notes, agents_commits => \@agents_commits, has_notes => $issue_has_notes, next => $next } , $plan_file );
            }

            $state->save_item( $id, { round => $round, tries => $total_tries, request_turns => $request_turns, last_reviewed => $commit, base_commit => $base_commit, agents_base => $agents_base, feedback => undef } );
            my $outcome = $is_issue ? 'ready-to-close'       : 'implemented';
            my $next    = $is_issue ? "aapp issue close $id" : "aapp done $id";
            return _finish_summary( $repo, \@cur_targets, { id => $id, outcome => $outcome, rounds => $round, tries => $total_tries, design_notes => \@design_notes, agents_commits => \@agents_commits, has_notes => $issue_has_notes, next => $next } , $plan_file );
        }

        if ($is_issue) {
            AAPP::Loop::Item::write_issue_findings( $repo, $id, $gb->{open_findings}, 'open' );
        }
        else {
            my $rev_cfg = $cfg->{roles}{reviewer};
            my $rev_env = {
                %$sign_env,
                AAPP_AGENT_NAME   => $rev_cfg->{vendor},
                AAPP_AGENT_VENDOR => $rev_cfg->{vendor},
                AAPP_AGENT_MODEL  => $rev_cfg->{model},
            };
            for my $f ( @{ $gb->{open_findings} } ) {
                my @flag_args = ( 'review', 'flag', $id );
                push @flag_args, 'file', $f->{file} if defined $f->{file} && $f->{file} ne '';
                push @flag_args, $f->{text};
                AAPP::Loop::Item::aapp_cmd( $worktree, $rev_env, @flag_args );
            }
            for my $d ( @{ $gb->{rejected_declines} } ) {
                AAPP::Loop::Item::aapp_cmd( $worktree, $rev_env, 'review', 'flag', $id, "Declined finding $d->{finding} not accepted: $d->{reason}" );
            }
        }

        my @fb_lines = map { "[$_->{file}] $_->{text}" } @{ $gb->{open_findings} };
        push @fb_lines, "review check failed: $review_check_err" if $review_check_err ne '';
        $feedback = join( "\n", @fb_lines );
        if ( $round >= $max_rounds ) {
            return _finish_summary( $repo, \@cur_targets, { id => $id, outcome => 'capped', rounds => $round, tries => $total_tries, design_notes => \@design_notes, agents_commits => \@agents_commits, reason => 'findings left after max rounds' } , $plan_file );
        }
    }

    return _finish_summary( $repo, \@initial_targets, { id => $id, outcome => 'failed', rounds => $round, tries => $total_tries, agents_commits => \@agents_commits } , $plan_file );
}

# Usage     : my ($ok, $err, $interrupted) = _run_request_turn(%opt)
# Purpose   : Runs the reviewer role to decide all pending amendment requests in one batch,
#             then executes `aapp amend approve` (no reason arg) or `aapp amend refuse`
#             under the reviewer's identity. Emits 10s heartbeats while waiting.
# Returns   : (1, undef, 0) on success, or (0, $reason, $interrupted_flag).
sub _run_request_turn
{
    my (%opt)     = @_;
    my $role_cfg  = $opt{cfg}{roles}{reviewer};
    my $max_tries = $opt{cfg}{limits}{max_tries};
    my $vc        = AAPP::Loop::Vendor::get( $role_cfg->{vendor} );
    my $plan_ctx  = $opt{plan_file} ? AAPP::Loop::Item::extract_plan_context( $opt{plan_file} ) : '';
    my $diff_res  = $opt{base_commit}
        ? AAPP::Loop::Runner::run( cmd => [ 'git', 'diff', "$opt{base_commit}..HEAD" ], cwd => $opt{worktree} )
        : { stdout => '' };
    my $prompt = AAPP::Loop::Item::reviewer_prompt(
        templates_dir => $opt{tpl_dir},
        task          => 'request',
        id            => $opt{id},
        plan_file     => $opt{plan_file},
        context       => $plan_ctx,
        diff          => $diff_res->{stdout} // '',
        requests      => $opt{pending},
    );
    my $agent_user = $opt{cfg}{isolation}{agent_user};
    my $isolated   = ( defined $agent_user && $agent_user ne '' ) ? 1 : 0;
    # Split env: agent CLI receives NO signing socket or secrets; aapp-loop signs amend decisions itself.
    my $agent_env = {
        %{ $isolated ? _iso_hook_env( $opt{repo}, $opt{kit_base} ) : {} },
        %{ $isolated ? AAPP::Loop::Signing::isolated_env() : {} },
        AAPP_AGENT_NAME   => $role_cfg->{vendor},
        AAPP_AGENT_VENDOR => $role_cfg->{vendor},
        AAPP_AGENT_MODEL  => $role_cfg->{model},
    };
    my $loop_sign_env = {
        %{ $opt{sign_env} // {} },
        AAPP_AGENT_NAME   => $role_cfg->{vendor},
        AAPP_AGENT_VENDOR => $role_cfg->{vendor},
        AAPP_AGENT_MODEL  => $role_cfg->{model},
    };
    my @ns = map { $_->{n} } @{ $opt{pending} };
    my ( $answers, $last_err );

    for my $try ( 1 .. $max_tries ) {
        return ( 0, 'interrupted during request turn', 1 ) if $opt{is_stopped}->();
        my ( $sig_ok, $sig_err ) = AAPP::Loop::Signing::test_signature( repo => $opt{worktree}, env => $opt{sign_env} );
        return ( 0, $sig_err, 1 ) if !$sig_ok;

        my $settings_file;
        my $cmd = _build_vendor_cmd( $vc, $opt{cfg}, 'reviewer', $opt{repo}, \$settings_file, $AAPP::Loop::Item::REQUEST_SCHEMA, [] );
        $opt{state}->event( 'turn_start', id => $opt{id}, role => 'request', vendor => $role_cfg->{vendor}, model => $role_cfg->{model}, round => $opt{round}, try => $try );
        _log("item $opt{id} r$opt{round} request try $try/$max_tries ($role_cfg->{vendor}:$role_cfg->{model})");
        my $t0            = time();
        my $last_hb       = $t0;
        my $last_activity = 'starting';
        my $on_line       = sub {
            my ($ln) = @_;
            my $ev = $vc->parse_event($ln);
            if ( ref $ev eq 'HASH' ) {
                my $k = $ev->{event} // $ev->{type} // '';
                $last_activity = $ev->{step_update}{tool_name} // $k if $k ne '';
            }
        };
        my $on_tick = sub {
            my $now = time();
            if ( $now - $last_hb >= 10 ) {
                my $elapsed = $now - $t0;
                _log("item $opt{id} r$opt{round} request try $try: still running (${elapsed}s, last=$last_activity)");
                $last_hb = $now;
            }
        };
        $opt{tries_ref} && ${ $opt{tries_ref} }++;
        my $pre_cfg_hash;
        if ($isolated) {
            my ( $hok, $hash, $herr ) = hash_git_config( $opt{repo}, $opt{worktree} );
            if ( !$hok ) {
                _cleanup_settings($settings_file);
                $opt{state}->event( 'config_tamper', id => $opt{id}, role => 'request', error => $herr );
                print STDERR "aapp-loop: .git/config changed during agent turn; stopping run\n";
                $opt{on_tamper}->() if $opt{on_tamper};
                return ( 0, $herr, 1, undef, 1 );
            }
            $pre_cfg_hash = $hash;
        }
        my $h = AAPP::Loop::Runner::start( cmd => $cmd, cwd => $opt{worktree}, env => $agent_env, stdin => $prompt, ( $isolated ? ( agent_user => $agent_user ) : () ) );
        $opt{set_handle}->($h);
        my $run_res = AAPP::Loop::Runner::wait( $h, on_line => $on_line, on_tick => $on_tick );
        $opt{set_handle}->(undef);
        my $dur = time() - $t0;
        _cleanup_settings($settings_file);

        my $raw_path = $opt{state}->save_turn_output( $opt{id}, $opt{round}, 'request', $try, ( $run_res->{stdout} // '' ) . "\n" . ( $run_res->{stderr} // '' ) );
        if ($isolated) {
            my ( $vok, $verr ) = _verify_git_config( $opt{repo}, $opt{worktree}, $pre_cfg_hash, $opt{state}, $opt{id}, 'request' );
            if ( !$vok ) {
                $opt{on_tamper}->() if $opt{on_tamper};
                return ( 0, $verr, 1, undef, 1 );
            }
        }
        return ( 0, 'interrupted during request turn', 1 ) if $opt{is_stopped}->();

        my $parsed = $vc->parse_result(%$run_res);
        $opt{state}->event( 'turn_end', id => $opt{id}, role => 'request', vendor => $role_cfg->{vendor}, model => ( $parsed->{model} || $role_cfg->{model} ), round => $opt{round}, try => $try, exit_code => $run_res->{exit_code}, duration_s => $dur, ok => ( $parsed->{ok} ? JSON::PP::true : JSON::PP::false ), log_path => $raw_path );
        if ( $parsed->{account_error} ) {
            _log("item $opt{id} r$opt{round} request try $try: account error: $parsed->{error} (log=$raw_path)");
            return ( 0, $parsed->{error} || 'account error in request turn', 1 );
        }
        if ( $parsed->{ok} ) {
            my ( $aok, $ans, $aerr ) = AAPP::Loop::Item::validate_request_answers( $parsed->{text}, \@ns );
            if ($aok) {
                _log("item $opt{id} r$opt{round} request try $try: ok (${dur}s)");
                $answers = $ans;
                last;
            }
            $last_err = $aerr;
            _log("item $opt{id} r$opt{round} request try $try: invalid answer: $aerr (log=$raw_path)");
        }
        else {
            $last_err = $parsed->{error} || 'request turn failed';
            _log("item $opt{id} r$opt{round} request try $try: failed (${dur}s): $last_err (log=$raw_path)");
        }
        if ( $try < $max_tries ) {
            $opt{state}->event( 'turn_retry', id => $opt{id}, role => 'request', round => $opt{round}, try => $try, reason => $last_err );
            my $wait = $opt{cfg}{limits}{retry_wait} // 0;
            sleep($wait) if $wait > 0;
        }
    }
    return ( 0, $last_err || 'request turn tries exhausted', 0 ) unless $answers;

    my @refusal_notes;
    for my $ans (@$answers) {
        my @args = $ans->{approve}
            ? ( 'amend', 'approve', $opt{id}, "R$ans->{n}" )
            : ( 'amend', 'refuse',  $opt{id}, "R$ans->{n}", $ans->{reason} );
        my $res = AAPP::Loop::Item::aapp_cmd( $opt{worktree}, $loop_sign_env, @args );
        my $verb = $ans->{approve} ? 'approve' : 'refuse';
        if ( $res->{exit_code} == 0 ) {
            _log("item $opt{id} r$opt{round} request R$ans->{n}: ${verb}d ($ans->{reason})");
            push @refusal_notes, "Request R$ans->{n} refused: $ans->{reason}" if !$ans->{approve};
        }
        else {
            my $err = $res->{stderr} || $res->{stdout} || "exit $res->{exit_code}";
            $err =~ s/^\s+|\s+$//g;
            _log("item $opt{id} r$opt{round} request R$ans->{n}: $verb failed: $err");
            if ( $ans->{approve} ) {
                # Per §2.9: if the kit refuses approve, refuse the request so it does not loop pending.
                my $rwhy = "Kit refused approval: $err";
                AAPP::Loop::Item::aapp_cmd( $opt{worktree}, $loop_sign_env, 'amend', 'refuse', $opt{id}, "R$ans->{n}", $rwhy );
                push @refusal_notes, "Request R$ans->{n} refused by kit: $err";
            }
        }
        $opt{state}->event( 'request_decision', id => $opt{id}, request => $ans->{n}, approve => ( $ans->{approve} ? JSON::PP::true : JSON::PP::false ), exit_code => $res->{exit_code} );
    }
    return ( 1, undef, 0, \@refusal_notes );
}

sub _check_models_available
{
    my ( $repo, $cfg ) = @_;
    my $agent_user = $cfg->{isolation}{agent_user};
    my $isolated   = ( defined $agent_user && $agent_user ne '' ) ? 1 : 0;
    my $agy_cmd = $cfg->{vendors}{antigravity}{cmd};
    my $agy_res = AAPP::Loop::Runner::run(
        cmd => [ $agy_cmd, 'models' ],
        cwd => $repo,
        ( $isolated ? ( env => AAPP::Loop::Signing::isolated_env(), agent_user => $agent_user ) : () ),
    );
    if ( $agy_res->{exit_code} != 0 ) {
        return ( 0, "antigravity model check failed ('$agy_cmd models' exited $agy_res->{exit_code}); run 'aapp-loop models'" );
    }
    my $agy_vc = AAPP::Loop::Vendor::get('antigravity');
    my ( $mok, $models, $merr ) = $agy_vc->parse_models( $agy_res->{stdout} // '' );
    if ( !$mok ) {
        return ( 0, "$merr; run 'aapp-loop models'" );
    }

    my %set = map { $_ => 1 } @$models;
    for my $role (qw(implementer reviewer)) {
        my $r = $cfg->{roles}{$role};
        next unless $r->{vendor} eq 'antigravity';
        if ( !$set{ $r->{model} } ) {
            return ( 0, "configured model '$r->{model}' for $role is not available; run 'aapp-loop models'" );
        }
    }
    return ( 1, undef );
}

sub _check_quota
{
    my (%opt)    = @_;
    my $min_pct  = $opt{is_issue} ? $opt{cfg}{limits}{min_quota_issue} : $opt{cfg}{limits}{min_quota_plan};
    my $cache    = $opt{cache} // {};
    my $warn_ref = $opt{warned_ref};

    for my $role (qw(implementer reviewer)) {
        my $r = $opt{cfg}{roles}{$role};
        my $q;
        if ( $r->{vendor} eq 'antigravity' ) {
            # Always read agy quota fresh per item and model group (F27).
            my $agent_user = $opt{cfg}{isolation}{agent_user};
            my $isolated   = ( defined $agent_user && $agent_user ne '' ) ? 1 : 0;
            my $res = AAPP::Loop::Runner::run(
                cmd => [ $opt{cfg}{vendors}{antigravity}{cmd}, 'usage', '--json' ],
                cwd => $opt{repo},
                ( $isolated ? ( env => AAPP::Loop::Signing::isolated_env(), agent_user => $agent_user ) : () ),
            );
            $q = AAPP::Loop::Vendor::Antigravity->parse_quota( $res->{stdout} // '', $r->{model} );
        }
        else {
            $q = $cache->{ $r->{vendor} };
        }
        next unless ref $q eq 'HASH';
        if ( $q->{unknown} ) {
            if ( $warn_ref && !$$warn_ref ) {
                $$warn_ref = 1;
                _log("quota unavailable for $r->{vendor}; continuing");
            }
            next;
        }
        my $reset = defined $q->{reset_at} ? " (resets $q->{reset_at})" : '';
        if ( $q->{weekly_exhausted} ) {
            return ( 0, "weekly quota exhausted for $r->{vendor}$reset" );
        }
        if ( defined $q->{remaining_pct} && $q->{remaining_pct} < $min_pct ) {
            return ( 0, "quota $q->{remaining_pct}% for $r->{vendor} is below minimum ${min_pct}%$reset" );
        }
    }
    return ( 1, undef );
}

sub _resolve_base_commit
{
    my ( $repo, $worktree, $pre_state, $is_issue ) = @_;
    if ( !$is_issue && $pre_state && defined $pre_state->{file} ) {
        my $pf = File::Spec->catfile( $repo, $pre_state->{file} );
        if ( eval { require AAPP::Doc::Plan; require AAPP::Constants; 1 } ) {
            my ( $rc, $doc ) = AAPP::Doc::Plan->plan_read($pf);
            if ( defined $rc && $rc == AAPP::Constants::RETURN_OK() && ref $doc ) {
                # AAPP::Doc::Head->base() returns a LIST ($sha, $branch), NOT a hashref (F45).
                my ( $sha, $branch ) = $doc->base();
                return $sha if defined $sha && $sha ne '';
            }
        }
    }
    if ($is_issue) {
        if ( eval { require AAPP::Issue; require AAPP::MiniPlan; 1 } ) {
            AAPP::Issue::forget_ledgers();
            my $open = AAPP::Issue::open_mini("$repo/.plans");
            if ( defined $open ) {
                my $mp = File::Spec->catfile( $repo, '.plans', 'current', AAPP::MiniPlan::issue_fix_name($open) );
                if ( -f $mp ) {
                    my $br = AAPP::Issue::fix_target_branch($mp);
                    if ( defined $br && $br ne '' ) {
                        my ( undef, undef, $mb_sha ) = AAPP::MiniPlan::changes( $mp, $br );
                        return $mb_sha if defined $mb_sha && $mb_sha =~ /^[0-9a-f]{7,40}$/;
                        if ( eval { require AAPP::Git::History; require AAPP::Constants; 1 } ) {
                            my ( $rc, $sha ) = AAPP::Git::History::merge_base( 'HEAD', $br, { dir => $worktree } );
                            return $sha if defined $rc && $rc == AAPP::Constants::RETURN_OK() && defined $sha && $sha =~ /^[0-9a-f]{7,40}$/;
                        }
                    }
                }
            }
        }
    }
    if ( eval { require AAPP::State; require AAPP::Git::History; require AAPP::Constants; 1 } ) {
        my $dev = AAPP::State::dev_branch($repo);
        if ( defined $dev && $dev ne '' ) {
            my ( $rc, $sha ) = AAPP::Git::History::merge_base( 'HEAD', $dev, { dir => $worktree } );
            return $sha if defined $rc && $rc == AAPP::Constants::RETURN_OK() && defined $sha && $sha =~ /^[0-9a-f]{7,40}$/;
        }
    }
    return _git_rev_parse( $worktree, 'HEAD' );
}

sub _load_issue_info
{
    my ( $repo, $id, $env, $send_notes ) = @_;
    my $clean = $id;
    $clean =~ s/^#//;
    my ( $symptom, $files, $notes, $has_notes ) = ( '', [], '', 0 );

    # Prefer the kit's canonical AAPP::Issue accessors (F40, F46).
    if ( eval { require AAPP::Issue; 1 } ) {
        AAPP::Issue::forget_ledgers();
        my $issue = eval { AAPP::Issue::issue_active($clean) };
        if ( ref $issue eq 'HASH' ) {
            $symptom = $issue->{symptom} // '';
            my @paths = AAPP::Issue::location_paths($issue);
            $files = \@paths if @paths;
        }
        my ( undef, $raw_notes ) = eval { AAPP::Issue::issue_text_get($clean) };
        if ( defined $raw_notes && $raw_notes =~ /\S/ ) {
            $has_notes = 1;
            if ($send_notes) {
                my @view = eval { AAPP::Issue::text_view($clean) };
                $notes = join( "\n", @view ) if @view;
            }
        }
        return ( $symptom, $files, $notes, $has_notes ) if ref $issue eq 'HASH' || $has_notes;
    }

    # Fallback to `aapp issue list json` when kit store is unavailable (e.g. mock CLI tests).
    my $lres = AAPP::Loop::Item::aapp_cmd( $repo, $env, 'issue', 'list', 'json' );
    if ( $lres->{exit_code} == 0 ) {
        my $data = eval { JSON::PP->new->decode( $lres->{stdout} // '' ) };
        if ( ref $data eq 'HASH' && ref $data->{issues} eq 'ARRAY' ) {
            for my $it ( @{ $data->{issues} } ) {
                next unless ref $it eq 'HASH';
                my $iid = $it->{id} // $it->{num} // '';
                $iid =~ s/^#//;
                next unless $iid eq $clean;
                $symptom   = $it->{symptom} // $it->{title} // '';
                $files     = $it->{files} if ref $it->{files} eq 'ARRAY';
                $has_notes = 1 if ( ( $it->{notes} // $it->{notes_count} // 0 ) > 0 );
                last;
            }
        }
    }
    if ( $send_notes && $has_notes ) {
        my $nres = AAPP::Loop::Item::aapp_cmd( $repo, $env, 'issue', 'list', 'note', $clean );
        $notes = $nres->{stdout} // '' if $nres->{exit_code} == 0;
    }
    return ( $symptom, $files, $notes, $has_notes );
}

sub _finish_summary
{
    my ( $repo, $targets, $summary, $plan_file ) = @_;
    my ( undef, $other_dirty ) = AAPP::Loop::Item::agents_dirty_files( $repo, $targets, $plan_file );
    $summary->{other_agents_dirty} = $other_dirty if @$other_dirty;
    return $summary;
}

sub _build_vendor_cmd
{
    my ( $vc, $cfg, $role, $repo, $settings_ref, $schema, $allow ) = @_;
    my $rc   = $cfg->{roles}{$role};
    my $vcfg = $cfg->{vendors}{ $rc->{vendor} };
    my @kit_dirs = grep { -d $_ } ( "$repo/.plans", "$repo/.agents" );
    my $settings_path;

    if ( $rc->{vendor} eq 'antigravity' ) {
        my $s = $vc->build_settings( role => $role, allow => ( $allow // $cfg->{commands}{allow} ) );
        my $agent_user  = $cfg->{isolation}{agent_user};
        my $agent_group = $cfg->{isolation}{agent_group};
        my ( $fh, $path );
        if ( defined $agent_user && $agent_user ne '' ) {
            # Place settings JSON in a 0750 group-readable dir so agent_user can read it without EACCES.
            my $sdir = File::Temp::tempdir( 'aapp-loop-agy-XXXXXX', TMPDIR => 1, CLEANUP => 0 );
            chmod( 0750, $sdir );
            if ( defined $agent_group && $agent_group ne '' ) {
                my $gid = getgrnam($agent_group);
                if ( !defined $gid ) {
                    File::Path::remove_tree($sdir);
                    die "aapp-loop: isolation.agent_group '$agent_group' does not exist\n";
                }
                if ( chown( -1, $gid, $sdir ) != 1 ) {
                    my $err = $!;
                    File::Path::remove_tree($sdir);
                    die "aapp-loop: chown group '$agent_group' on '$sdir' failed: $err\n";
                }
            }
            $path = File::Spec->catfile( $sdir, 'settings.json' );
            open( $fh, '>', $path ) or die "write $path: $!";
            chmod( 0640, $path );
            if ( defined $agent_group && $agent_group ne '' ) {
                my $gid = getgrnam($agent_group);
                if ( !defined $gid || chown( -1, $gid, $path ) != 1 ) {
                    my $err = $!;
                    close($fh);
                    File::Path::remove_tree($sdir);
                    die "aapp-loop: chown group '$agent_group' on '$path' failed: $err\n";
                }
            }
        }
        else {
            ( $fh, $path ) = File::Temp::tempfile( 'aapp-loop-agy-XXXXXX', TMPDIR => 1, SUFFIX => '.json' );
        }
        print {$fh} JSON::PP->new->utf8->canonical->encode($s);
        close($fh);
        $settings_path = $path;
        $$settings_ref = $path;
    }

    return $vc->build_cmd(
        cmd         => $vcfg->{cmd},
        role        => $role,
        model       => $rc->{model},
        effort      => $rc->{effort},
        settings    => $settings_path,
        kit_dirs    => \@kit_dirs,
        allow       => ( $allow // $cfg->{commands}{allow} ),
        json_schema => $schema,
    );
}

sub _git_rev_parse
{
    my ( $dir, $ref ) = @_;
    return '' if !defined $dir || !-d $dir;
    my $res = AAPP::Loop::Runner::run( cmd => [ 'git', 'rev-parse', $ref ], cwd => $dir );
    return '' if $res->{exit_code} != 0;
    chomp( my $sha = $res->{stdout} // '' );
    return $sha;
}

# Usage     : my ($wt, $err) = AAPP::Loop::_resolve_item_worktree($repo, $id, $is_issue, $start_res, $plan_file)
# Purpose   : Resolves the item's worktree via AAPP::Plan::worktree_abs without guessing paths.
#             Refuses the item if a recorded worktree is missing instead of returning the main checkout (F55).
# Returns   : ($worktree_path, undef) or (undef, $error).
sub _resolve_item_worktree
{
    my ( $repo, $id, $is_issue, $start_res, $plan_file ) = @_;
    my $pf = $plan_file;
    if ( $is_issue && !defined $pf ) {
        require AAPP::MiniPlan;
        my $mp = File::Spec->catfile( $repo, '.plans', 'current', AAPP::MiniPlan::issue_fix_name($id) );
        $pf = $mp if -f $mp;
    }

    if ( defined $pf && -f $pf && eval { require AAPP::Plan; 1 } ) {
        my ( $wt, undef, $recorded ) = AAPP::Plan::worktree_abs($pf);
        if ( defined $recorded && $recorded ne '' ) {
            if ( defined $wt && -d $wt ) {
                return ( $wt, undef );
            }
            return ( undef, "recorded worktree '$recorded' for $id is missing" );
        }
    }

    my $out = ( $start_res->{stdout} // '' ) . "\n" . ( $start_res->{stderr} // '' );
    if ( $out =~ /^\s*Worktree\s*:\s*(.+?)\s*$/m ) {
        my $printed = $1;
        return ( $printed, undef ) if -d $printed;
        return ( undef, "reported worktree '$printed' for $id is missing" );
    }

    return ( $repo, undef );
}

sub _log
{
    my ($msg) = @_;
    require AAPP::JSON;
    my $ts = AAPP::JSON::utc_now();
    $ts =~ tr/T/ /;
    $ts =~ s/Z\z//;
    print STDERR "[$ts] [aapp-loop] $msg\n";
}

sub _is_paused
{
    my ($repo) = @_;
    return 0 unless eval { require AAPP::Paths; require AAPP::Pause; 1 };
    my $snap = AAPP::Paths::state_file('aapp_paused');
    return 0 unless defined $snap;
    return AAPP::Pause::is_paused( { snapshot => $snap, plans => "$repo/.plans" } );
}

sub _iso_hook_env
{
    my ( $repo, $kit_base ) = @_;
    my $kit_lib = ( defined $kit_base && $kit_base ne '' ) ? "$kit_base/lib" : $ENV{AAPP_LIB};
    return {
        ( defined $kit_lib && $kit_lib ne '' ? ( AAPP_LIB => $kit_lib ) : () ),
        ( defined $repo    && $repo    ne '' ? ( REPO_ROOT => $repo, AAPP_REPO_ROOT => $repo ) : () ),
    };
}

sub _cleanup_settings
{
    my ($path) = @_;
    return unless defined $path;
    unlink($path) if -f $path;
    my $dir = File::Basename::dirname($path);
    if ( defined $dir && $dir =~ /aapp-loop-agy-/ && -d $dir ) {
        File::Path::remove_tree($dir);
    }
}

sub _release_lock
{
    my ($locked) = @_;
    if ($locked) {
        eval { AAPP::Paths::lock_release('loop'); 1 };
    }
}

# Usage     : my $kit_cfg = AAPP::Loop::_load_kit_settings()
# Purpose   : Snapshots all kit settings used by the loop and implementer prompt
#             once at startup via AAPP::Config and AAPP::Governance.
# Returns   : Hashref of snapshotted kit settings.
sub _load_kit_settings
{
    require AAPP::Config;
    require AAPP::Governance;
    require AAPP::Constants;

    my ( $ac_rc, $ac_on ) = AAPP::Config::issue_auto_close();
    my $auto_close = ( defined $ac_rc && $ac_rc == AAPP::Constants::RETURN_OK() && $ac_on ) ? 'true' : 'false';

    return {
        test_cmd               => scalar( AAPP::Config::get('aapp.testCommand') ),
        plan_worktrees         => lc( scalar( AAPP::Config::get('aapp.planWorktrees') ) // 'off' ),
        governance             => scalar( AAPP::Governance::governance_mode() ),
        governance_handler     => scalar( AAPP::Governance::governance_handler() ),
        integrate              => scalar( AAPP::Config::get('aapp.integrate') ),
        issue_auto_close       => $auto_close,
        commit_mode            => scalar( AAPP::Config::get('aapp.commitMode') ),
        changelog_mode         => scalar( AAPP::Config::get('aapp.changelogMode') ),
        ai_attribution         => scalar( AAPP::Config::get('aapp.aiAttribution') ),
        subject_max_len        => scalar( AAPP::Config::get('aapp.subjectMaxLen') ),
        changelog_max_len      => scalar( AAPP::Config::get('aapp.changelogMaxLen') ),
        fix_max_files          => scalar( AAPP::Config::get('aapp.fixMaxFiles') ),
        fix_max_lines          => scalar( AAPP::Config::get('aapp.fixMaxLines') ),
        max_emergency_hotfixes => scalar( AAPP::Config::get('aapp.maxEmergencyHotfixes') ),
        dev_branch             => scalar( AAPP::Config::get('aapp.devBranch') ),
        require_gpg_signing    => scalar( AAPP::Config::get('aapp.requireGpgSigning') ),
    };
}

# Usage     : my ($ok, $digest, $err) = AAPP::Loop::hash_git_config($repo, $worktree)
# Purpose   : Computes a SHA-256 digest of raw .git/config bytes (plus [include]/[includeIf]
#             and config.worktree when enabled) directly in Perl without invoking git.
# Returns   : (1, $hex_digest, undef) on success, or (0, undef, $error) on failure/symlink.
sub hash_git_config
{
    my ( $repo, $worktree ) = @_;
    return ( 0, undef, 'repo path required for git config hash' ) if !defined $repo || $repo eq '';

    my ( $gok, $git_dir, $gerr ) = _resolve_git_dir_raw($repo);
    return ( 0, undef, $gerr ) if !$gok;

    my $common_dir = $git_dir;
    my $commondir_file = File::Spec->catfile( $git_dir, 'commondir' );
    if ( lstat($commondir_file) ) {
        return ( 0, undef, "refusing symlink '$commondir_file'" ) if -l _;
        if ( -f _ ) {
            open( my $cfh, '<:raw', $commondir_file ) or return ( 0, undef, "cannot read '$commondir_file': $!" );
            chomp( my $rel = <$cfh> // '' );
            close($cfh);
            $rel =~ s/\r\z//;
            $common_dir = File::Spec->rel2abs( $rel, $git_dir ) if $rel ne '';
        }
    }

    my $main_cfg = File::Spec->catfile( $common_dir, 'config' );
    my ( %seen, @parts, $has_wt_config );
    my ( $hok, $herr ) = _hash_git_config_file( $main_cfg, \%seen, \@parts, \$has_wt_config );
    return ( 0, undef, $herr ) if !$hok;

    if ( $has_wt_config && defined $worktree && $worktree ne '' ) {
        my ( $wok, $wt_git_dir, $werr ) = _resolve_git_dir_raw($worktree);
        return ( 0, undef, $werr ) if !$wok;
        my $wt_cfg = File::Spec->catfile( $wt_git_dir, 'config.worktree' );
        if ( lstat($wt_cfg) ) {
            my ( $wt_ok, $wt_err ) = _hash_git_config_file( $wt_cfg, \%seen, \@parts, \$has_wt_config );
            return ( 0, undef, $wt_err ) if !$wt_ok;
        }
        else {
            push @parts, "$wt_cfg\0MISSING\n";
        }
    }

    my $combined = Digest::SHA::sha256_hex( join( '', sort @parts ) );
    return ( 1, $combined, undef );
}

sub _resolve_git_dir_raw
{
    my ($dir) = @_;
    my $dotgit = File::Spec->catfile( $dir, '.git' );
    return ( 0, undef, "missing '.git' under '$dir'" ) unless lstat($dotgit);
    return ( 0, undef, "refusing symlink '$dotgit'" ) if -l _;
    return ( 1, $dotgit, undef ) if -d _;
    if ( -f _ ) {
        open( my $fh, '<:raw', $dotgit ) or return ( 0, undef, "cannot read '$dotgit': $!" );
        my $line = <$fh> // '';
        close($fh);
        if ( $line =~ /\Agitdir:\s*(.+?)\s*\z/ ) {
            my $target = File::Spec->rel2abs( $1, $dir );
            return ( 0, undef, "refusing symlink gitdir '$target'" ) if lstat($target) && -l _;
            return ( 1, $target, undef ) if -d $target;
            return ( 0, undef, "gitdir '$target' is not a directory" );
        }
        return ( 0, undef, "unrecognized .git file format at '$dotgit'" );
    }
    return ( 0, undef, "unsupported '.git' entry at '$dotgit'" );
}

sub _hash_git_config_file
{
    my ( $path, $seen, $parts, $wt_cfg_ref ) = @_;
    return ( 0, "missing git config '$path'" ) unless lstat($path);
    return ( 0, "refusing symlink git config '$path'" ) if -l _;
    return ( 0, "git config '$path' is not a regular file" ) unless -f _;

    my $canon = Cwd::realpath($path) // File::Spec->canonpath($path);
    return ( 1, undef ) if $seen->{$canon}++;

    open( my $fh, '<:raw', $path ) or return ( 0, "cannot read git config '$path': $!" );
    my $raw = do { local $/; <$fh> } // '';
    close($fh);

    my $hex = Digest::SHA::sha256_hex($raw);
    push @$parts, "$canon\0$hex\n";

    my $section = '';
    my $dir     = File::Basename::dirname($canon);
    for my $line ( split /\r?\n/, $raw ) {
        next if $line =~ /\A\s*(?:[#;]|\z)/;
        if ( $line =~ /\A\s*\[\s*([A-Za-z0-9.-]+)(?:\s+"([^"]*)")?\s*\]/ ) {
            $section = lc($1);
            next;
        }
        if ( $section eq 'extensions' && $line =~ /\A\s*worktreeconfig\s*=\s*(true|yes|1|on)\b/i ) {
            $$wt_cfg_ref = 1 if ref $wt_cfg_ref;
        }
        elsif ( ( $section eq 'include' || $section eq 'includeif' ) && $line =~ /\A\s*path\s*=\s*(.+?)\s*\z/i ) {
            my $inc = $1;
            $inc =~ s/\s*[#;].*\z// unless $inc =~ /\A"/;
            $inc =~ s/\A"(.*)"\z/$1/;
            $inc =~ s/\A~\//$ENV{HOME}\// if defined $ENV{HOME} && $ENV{HOME} ne '';
            my $inc_abs = File::Spec->rel2abs( $inc, $dir );
            if ( lstat($inc_abs) ) {
                my ( $iok, $ierr ) = _hash_git_config_file( $inc_abs, $seen, $parts, $wt_cfg_ref );
                return ( 0, $ierr ) if !$iok;
            }
            else {
                push @$parts, "$inc_abs\0MISSING\n";
            }
        }
    }

    return ( 1, undef );
}

sub _verify_git_config
{
    my ( $repo, $worktree, $expected, $state, $id, $role ) = @_;
    my ( $ok, $cur, $err ) = hash_git_config( $repo, $worktree );
    if ( !$ok || !defined $expected || $cur ne $expected ) {
        $state->event(
            'config_tamper',
            id   => $id,
            role => $role,
            ( $ok ? ( expected => $expected, actual => $cur ) : ( error => $err ) ),
        );
        print STDERR "aapp-loop: .git/config changed during agent turn; stopping run\n";
        return ( 0, '.git/config changed during agent turn; stopping run' );
    }
    return ( 1, undef );
}

1;
