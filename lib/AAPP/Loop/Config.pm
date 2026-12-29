package AAPP::Loop::Config;

use strict;
use warnings;
use utf8;
use v5.26;

use File::Basename ();
use File::Spec     ();

my %SECTION_KEYS = (
    roles                => { implementer => 1, reviewer => 1 },
    limits               => {
        max_rounds        => 1,
        max_items         => 1,
        max_tries         => 1,
        max_request_turns => 1,
        retry_wait        => 1,
        min_quota_plan    => 1,
        min_quota_issue   => 1,
    },
    commands             => { allow => 1, allow_extra => 1 },
    issues               => { send_notes => 1 },
    logs                 => { dir => 1 },
    isolation            => { agent_user => 1, agent_group => 1, max_signs_per_turn => 1 },
    signing              => { format => 1, key => 1, passphrase_cmd => 1 },
    'vendor.antigravity' => { cmd => 1, model_low => 1, model_high => 1 },
    'vendor.claude'      => { cmd => 1, model_low => 1, effort_low => 1, model_high => 1, effort_high => 1 },
);

my @REQUIRED_SECTIONS = qw(roles limits commands issues vendor.antigravity vendor.claude);

# Usage     : my $path = AAPP::Loop::Config::default_path()
# Purpose   : Returns the central system loop.conf path using AAPP::Loop::Kit::sys_conf_dir.
# Returns   : Absolute path to <sys_conf_dir>/loop.conf.
sub default_path
{
    require AAPP::Loop::Kit;
    return File::Spec->catfile( AAPP::Loop::Kit::sys_conf_dir(), 'loop.conf' );
}

# Usage     : my $path = AAPP::Loop::Config::repo_config_path($repo_root)
# Purpose   : Returns the per-repo system loop.conf path under <sys_conf_dir>/loop/<repo-id>/loop.conf.
# Returns   : Absolute path to per-repo loop.conf.
sub repo_config_path
{
    my ($repo_root) = @_;
    require AAPP::Loop::Kit;
    my $id = AAPP::Loop::Kit::repo_id($repo_root);
    return File::Spec->catfile( AAPP::Loop::Kit::sys_conf_dir(), 'loop', $id, 'loop.conf' );
}

# Usage     : my $path = AAPP::Loop::Config::template_path()
# Purpose   : Returns the starter templates/loop/loop.conf.example path.
# Returns   : Absolute path to loop.conf.example.
sub template_path
{
    my $here = File::Basename::dirname(__FILE__);
    return File::Spec->catfile( $here, '..', '..', '..', 'templates', 'loop', 'loop.conf.example' );
}

# Usage     : my ($ok, $cfg, $err) = AAPP::Loop::Config::load($explicit_path, repo => $repo_root, explicit => 0|1)
# Purpose   : Reads and merges up to three layers (central -> per-repo -> cli), validates ownership
#             for central and per-repo files, enforces per-layer security rules and forbidden
#             allow/allow_extra prefixes, tracks key origins and ordered sources, and validates
#             the merged config.
# Returns   : (1, \%cfg, undef) on success, or (0, undef, $error).
sub load
{
    my ( $explicit_path, %opt ) = @_;
    my $explicit = $opt{explicit} ? 1 : 0;
    my $repo     = $opt{repo};

    my @layers;
    push @layers, { name => 'central', path => default_path(), check_owner => 1, required => 0 };
    if ( defined $repo && $repo ne '' ) {
        push @layers, { name => 'per-repo', path => repo_config_path($repo), check_owner => 1, required => 0 };
    }
    if ( defined $explicit_path && $explicit_path ne '' ) {
        push @layers, { name => 'cli', path => $explicit_path, check_owner => !$explicit, required => 1 };
    }

    return _load_layers( \@layers, explicit => $explicit );
}

# Usage     : my ($ok, $cfg, $err) = _load_layers(\@layers, explicit => 0|1)
# Purpose   : Reads, validates, and merges an ordered list of config layers key-by-key,
#             tracking key origins and ordered sources. Split out for direct multi-layer tests.
# Returns   : (1, \%cfg, undef) on success, or (0, undef, $error).
sub _load_layers
{
    my ( $layers, %opt ) = @_;
    my $explicit = $opt{explicit} ? 1 : 0;

    my %merged;
    my %origin;
    my @sources;

    for my $layer (@$layers) {
        my $p = $layer->{path};
        if ( !-f $p ) {
            if ( $layer->{required} ) {
                return ( 0, undef, "config file '$p': missing or unreadable" );
            }
            next;
        }
        if ( !-r $p ) {
            return ( 0, undef, "config file '$p': missing or unreadable" );
        }

        if ( $layer->{check_owner} ) {
            my @st = stat($p);
            return ( 0, undef, "config file '$p': cannot stat: $!" ) unless @st;
            my ( $mode, $uid ) = @st[ 2, 4 ];
            if ( $uid != 0 ) {
                return ( 0, undef, "config file '$p': must be owned by root" );
            }
            if ( $mode & 0022 ) {
                return ( 0, undef, "config file '$p': must not be writable by group or others" );
            }
        }

        my ( $pok, $raw, $perr ) = _parse_ini($p);
        return ( 0, undef, $perr ) if !$pok;

        # Validate per-layer command entries immediately so forbidden prefixes are caught at every layer.
        for my $list_key (qw(allow allow_extra)) {
            next unless exists $raw->{commands}{$list_key};
            for my $cmd ( @{ $raw->{commands}{$list_key} } ) {
                if ( !defined $cmd || $cmd eq '' ) {
                    return ( 0, undef, "config file '$p': empty 'commands.$list_key' entry" );
                }
                if ( is_forbidden_allow($cmd) ) {
                    return ( 0, undef, "config file '$p': 'commands.$list_key' entry '$cmd' permits approving/refusing amendments" );
                }
            }
        }

        push @sources, $p;

        for my $sec ( keys %$raw ) {
            $merged{$sec} //= {};
            if ( $sec eq 'commands' ) {
                if ( exists $raw->{commands}{allow} ) {
                    # Higher-layer allow replaces the lower layer's list so per-repo can restrict defaults.
                    $merged{commands}{allow}  = [ @{ $raw->{commands}{allow} } ];
                    $origin{'commands.allow'} = $p;
                }
                if ( exists $raw->{commands}{allow_extra} ) {
                    # Higher-layer allow_extra appends to the merged allow list.
                    push @{ $merged{commands}{allow} }, @{ $raw->{commands}{allow_extra} };
                    $origin{'commands.allow_extra'} = $p;
                }
            }
            else {
                for my $key ( keys %{ $raw->{$sec} } ) {
                    $merged{$sec}{$key} = $raw->{$sec}{$key};
                    $origin{"$sec.$key"} = $p;
                }
            }
        }
    }

    if ( !@sources ) {
        my $hint = default_path();
        return ( 0, undef, "no config file found (checked '$hint')" );
    }

    return _validate( $sources[-1], \%merged, $explicit, \@sources, \%origin );
}

# Usage     : my ($ok, $raw, $err) = _parse_ini($path)
# Purpose   : Parses loop.conf INI sections and key=value lines; keeps repeated allow/allow_extra lines.
# Returns   : (1, \%sections, undef) or (0, undef, $error).
sub _parse_ini
{
    my ($path) = @_;
    open( my $fh, '<:utf8', $path ) or return ( 0, undef, "config file '$path': cannot open: $!" );

    my %data;
    my $section;
    my $lineno = 0;

    while ( my $line = <$fh> ) {
        $lineno++;
        $line =~ s/\r?\n\z//;
        next if $line =~ /^\s*(?:[#;]|$)/;

        if ( $line =~ /^\s*\[([^\[\]]+?)\]\s*$/ ) {
            $section = $1;
            $section =~ s/^\s+|\s+$//g;
            if ( !exists $SECTION_KEYS{$section} ) {
                close($fh);
                return ( 0, undef, "config file '$path' line $lineno: unknown section [$section]" );
            }
            $data{$section} //= {};
            next;
        }

        if ( !defined $section ) {
            close($fh);
            return ( 0, undef, "config file '$path' line $lineno: key outside any section" );
        }

        if ( $line !~ /^\s*([A-Za-z0-9_]+)\s*=\s*(.*?)\s*$/ ) {
            close($fh);
            return ( 0, undef, "config file '$path' line $lineno: invalid line" );
        }
        my ( $key, $val ) = ( $1, $2 );
        if ( !$SECTION_KEYS{$section}{$key} ) {
            close($fh);
            return ( 0, undef, "config file '$path': unknown key '$section.$key'" );
        }

        if ( $section eq 'commands' && ( $key eq 'allow' || $key eq 'allow_extra' ) ) {
            push @{ $data{commands}{$key} }, $val;
        }
        else {
            $data{$section}{$key} = $val;
        }
    }

    close($fh);
    return ( 1, \%data, undef );
}

# Usage     : my ($ok, $cfg, $err) = _validate($path, \%raw, $explicit, \@sources, \%origin)
# Purpose   : Enforces required sections/keys, integer ceilings, role tier rules, boolean parsing,
#             forbidden allow prefixes, optional [signing] and optional [logs].dir validation.
# Returns   : (1, \%cfg, undef) or (0, undef, $error).
sub _validate
{
    my ( $path, $raw, $explicit, $sources, $origin ) = @_;

    for my $sec (@REQUIRED_SECTIONS) {
        if ( !exists $raw->{$sec} ) {
            return ( 0, undef, "config file '$path': missing section [$sec]" );
        }
        for my $key ( sort keys %{ $SECTION_KEYS{$sec} } ) {
            next if $sec eq 'commands' && $key eq 'allow_extra';
            if ( $sec eq 'commands' && $key eq 'allow' ) {
                if ( !$raw->{commands}{allow} || !@{ $raw->{commands}{allow} } ) {
                    return ( 0, undef, "config file '$path': missing key 'commands.allow'" );
                }
            }
            elsif ( !defined $raw->{$sec}{$key} || $raw->{$sec}{$key} eq '' ) {
                return ( 0, undef, "config file '$path': missing key '$sec.$key'" );
            }
        }
    }

    my %limits;
    for my $k (qw(max_rounds max_items max_tries max_request_turns retry_wait min_quota_plan min_quota_issue)) {
        my $v = $raw->{limits}{$k};
        if ( $v !~ /^\d+$/ ) {
            return ( 0, undef, "config file '$path': 'limits.$k' must be a non-negative integer" );
        }
        $limits{$k} = 0 + $v;
    }

    if ( $limits{max_rounds} < 1 || $limits{max_rounds} > 2 ) {
        return ( 0, undef, "config file '$path': 'limits.max_rounds' must be between 1 and 2" );
    }
    if ( $limits{max_tries} < 1 || $limits{max_tries} > 5 ) {
        return ( 0, undef, "config file '$path': 'limits.max_tries' must be between 1 and 5" );
    }
    if ( $limits{max_items} < 1 ) {
        return ( 0, undef, "config file '$path': 'limits.max_items' must be >= 1" );
    }
    if ( $limits{max_request_turns} < 1 ) {
        return ( 0, undef, "config file '$path': 'limits.max_request_turns' must be >= 1" );
    }
    if ( $limits{min_quota_plan} > 100 || $limits{min_quota_issue} > 100 ) {
        return ( 0, undef, "config file '$path': quota minimums must be between 0 and 100" );
    }

    my $sn_raw = lc( $raw->{issues}{send_notes} );
    my $send_notes;
    if ( $sn_raw eq 'true' || $sn_raw eq '1' || $sn_raw eq 'yes' ) {
        $send_notes = 1;
    }
    elsif ( $sn_raw eq 'false' || $sn_raw eq '0' || $sn_raw eq 'no' ) {
        $send_notes = 0;
    }
    else {
        return ( 0, undef, "config file '$path': 'issues.send_notes' must be true or false" );
    }

    for my $cmd ( @{ $raw->{commands}{allow} } ) {
        if ( !defined $cmd || $cmd eq '' ) {
            return ( 0, undef, "config file '$path': empty 'commands.allow' entry" );
        }
        if ( is_forbidden_allow($cmd) ) {
            return ( 0, undef, "config file '$path': 'commands.allow' entry '$cmd' permits approving/refusing amendments" );
        }
    }

    my %roles;
    for my $role (qw(implementer reviewer)) {
        my ( $rok, $rinfo, $rerr ) = _resolve_role( $path, $role, $raw->{roles}{$role}, $raw );
        return ( 0, undef, $rerr ) if !$rok;
        $roles{$role} = $rinfo;
    }

    if (   defined $roles{implementer}{tier}
        && defined $roles{reviewer}{tier}
        && $roles{implementer}{tier} eq 'high'
        && $roles{reviewer}{tier} eq 'low' )
    {
        return ( 0, undef, "config file '$path': reviewer tier 'low' cannot be lower than implementer tier 'high'" );
    }

    my $logs = {};
    if ( exists $raw->{logs} ) {
        my $dir = $raw->{logs}{dir} // '';
        if ( $dir eq '' ) {
            return ( 0, undef, "config file '$path': 'logs.dir' must be non-empty" );
        }
        $logs = { dir => $dir };
    }

    my $isolation = {};
    if ( exists $raw->{isolation} ) {
        my $user = $raw->{isolation}{agent_user} // '';
        if ( $user eq '' ) {
            return ( 0, undef, "config file '$path': 'isolation.agent_user' is required when [isolation] is present" );
        }
        if ( $user !~ /\A[A-Za-z_][A-Za-z0-9_.-]*\$?\z/ ) {
            return ( 0, undef, "config file '$path': invalid 'isolation.agent_user' value '$user'" );
        }
        if ( $user eq 'root' ) {
            return ( 0, undef, "config file '$path': 'isolation.agent_user' must not be root" );
        }
        my @pw = getpwnam($user);
        if ( @pw && $pw[2] == 0 ) {
            return ( 0, undef, "config file '$path': 'isolation.agent_user' '$user' must not resolve to UID 0" );
        }
        my $grp = $raw->{isolation}{agent_group};
        if ( defined $grp && $grp ne '' && $grp !~ /\A[A-Za-z_][A-Za-z0-9_.-]*\$?\z/ ) {
            return ( 0, undef, "config file '$path': invalid 'isolation.agent_group' value '$grp'" );
        }
        my $ms_raw = $raw->{isolation}{max_signs_per_turn};
        my $ms;
        if ( defined $ms_raw && $ms_raw ne '' ) {
            if ( $ms_raw !~ /\A[1-9]\d*\z/ ) {
                return ( 0, undef, "config file '$path': 'isolation.max_signs_per_turn' must be a positive integer" );
            }
            $ms = 0 + $ms_raw;
        }
        $isolation = {
            agent_user => $user,
            ( defined $grp && $grp ne '' ? ( agent_group        => $grp ) : () ),
            ( defined $ms                ? ( max_signs_per_turn => $ms )  : () ),
        };
    }

    my $signing = {};
    if ( exists $raw->{signing} ) {
        my $fmt = $raw->{signing}{format} // '';
        my $key = $raw->{signing}{key}    // '';
        if ( $fmt ne 'ssh' && $fmt ne 'openpgp' ) {
            return ( 0, undef, "config file '$path': 'signing.format' must be 'ssh' or 'openpgp'" );
        }
        if ( $key eq '' ) {
            return ( 0, undef, "config file '$path': missing key 'signing.key'" );
        }
        $signing = {
            format => $fmt,
            key    => $key,
            ( defined $raw->{signing}{passphrase_cmd} && $raw->{signing}{passphrase_cmd} ne ''
                ? ( passphrase_cmd => $raw->{signing}{passphrase_cmd} )
                : () ),
        };
    }

    my %cfg = (
        path     => $path,
        sources  => $sources // [$path],
        origin   => $origin  // {},
        explicit => $explicit,
        roles    => \%roles,
        limits   => \%limits,
        commands => { allow => [ @{ $raw->{commands}{allow} } ] },
        issues   => { send_notes => $send_notes },
        logs      => $logs,
        isolation => $isolation,
        signing   => $signing,
        vendors  => {
            antigravity => { %{ $raw->{'vendor.antigravity'} } },
            claude      => { %{ $raw->{'vendor.claude'} } },
        },
    );

    return ( 1, \%cfg, undef );
}

# Usage     : if (AAPP::Loop::Config::is_forbidden_allow($prefix)) { ... }
# Purpose   : Checks whether an allow prefix would let an implementer run
#             `aapp amend approve`, `aapp amend refuse`, or `aapp amend decision`.
# Returns   : 1 if forbidden, 0 if allowed.
sub is_forbidden_allow
{
    my ($prefix) = @_;
    my $norm = $prefix;
    $norm =~ s/^\s+|\s+$//g;
    $norm =~ s/\s+/ /g;
    for my $target ( 'aapp amend approve', 'aapp amend refuse', 'aapp amend decision' ) {
        return 1 if $target eq $norm;
        return 1 if index( $target, "$norm " ) == 0;
        return 1 if index( $norm, "$target " ) == 0;
    }
    return 0;
}

# Usage     : my ($ok, $role, $err) = _resolve_role($path, $name, $spec, \%raw)
# Purpose   : Parses `<vendor>:low|high|<model-id>` and resolves configured model/effort.
# Returns   : (1, \%role, undef) or (0, undef, $error).
sub _resolve_role
{
    my ( $path, $role, $spec, $raw ) = @_;
    if ( $spec !~ /^([a-z0-9_-]+):(.+)$/ ) {
        return ( 0, undef, "config file '$path': invalid 'roles.$role' value '$spec'" );
    }
    my ( $vendor, $target ) = ( $1, $2 );
    if ( $vendor ne 'antigravity' && $vendor ne 'claude' ) {
        return ( 0, undef, "config file '$path': unknown vendor '$vendor' in 'roles.$role'" );
    }
    my $vsec = $raw->{"vendor.$vendor"};
    my %info = ( vendor => $vendor, raw => $spec );
    if ( $target eq 'low' || $target eq 'high' ) {
        $info{tier}   = $target;
        $info{model}  = $vsec->{"model_$target"};
        $info{effort} = $vsec->{"effort_$target"} if exists $vsec->{"effort_$target"};
    }
    else {
        $info{tier}  = undef;
        $info{model} = $target;
        $info{effort} = $vsec->{effort_low} if $vendor eq 'claude' && exists $vsec->{effort_low};
    }
    return ( 1, \%info, undef );
}

# Usage     : my $text = AAPP::Loop::Config::propose($existing_cfg, \%available_models)
# Purpose   : Builds a complete proposed loop.conf text from templates/loop/loop.conf.example
#             (when no existing config is passed) or preserving existing choices, [logs], and
#             [signing], listing available model ids as comments and marking any missing model.
# Returns   : String content for the proposed loop.conf.
sub propose
{
    my ( $cfg, $available ) = @_;
    my $agy_avail    = $available->{antigravity} // [];
    my $claude_avail = $available->{claude}      // {};

    my %agy_set = map { $_ => 1 } @$agy_avail;
    my $agy_comments = join( "\n", map { "# available: $_" } @$agy_avail );
    $agy_comments = "# available: (none)" if $agy_comments eq '';

    my $claude_comments = join( "\n", map { "# available: $_ -> $claude_avail->{$_}" } sort keys %$claude_avail );
    $claude_comments = "# available: (none)" if $claude_comments eq '';

    if ( !$cfg ) {
        my $tpl = template_path();
        open( my $fh, '<:utf8', $tpl ) or die "AAPP::Loop::Config::propose: cannot read template '$tpl': $!";
        my $text = do { local $/; <$fh> };
        close($fh);

        my $agy_low  = $agy_avail->[0]  // '<id from: aapp-loop models>';
        my $agy_high = $agy_avail->[-1] // '<id from: aapp-loop models>';
        $text =~ s/^(\[vendor\.antigravity\]\r?\n)/$1$agy_comments\n/m;
        $text =~ s/^(model_low\s*=\s*)<id from: aapp-loop models>$/$1$agy_low/m;
        $text =~ s/^(model_high\s*=\s*)<id from: aapp-loop models>$/$1$agy_high/m;
        $text =~ s/^(\[vendor\.claude\]\r?\n)/$1$claude_comments\n/m;
        return $text;
    }

    my $impl = $cfg->{roles}{implementer}{raw} // '';
    my $rev  = $cfg->{roles}{reviewer}{raw}    // '';
    my $l    = $cfg->{limits};
    my $allow_lines = join( "\n", map { "allow = $_" } @{ $cfg->{commands}{allow} } );
    my $sn = $cfg->{issues}{send_notes} ? 'true' : 'false';

    my $agy_cmd       = $cfg->{vendors}{antigravity}{cmd};
    my $agy_low       = $cfg->{vendors}{antigravity}{model_low};
    my $agy_high      = $cfg->{vendors}{antigravity}{model_high};
    my $agy_low_line  = ( !$agy_set{$agy_low}  ? "# MISSING: $agy_low\n"  : '' ) . "model_low  = $agy_low";
    my $agy_high_line = ( !$agy_set{$agy_high} ? "# MISSING: $agy_high\n" : '' ) . "model_high = $agy_high";

    my $cl_cmd  = $cfg->{vendors}{claude}{cmd};
    my $cl_low  = $cfg->{vendors}{claude}{model_low};
    my $cl_el   = $cfg->{vendors}{claude}{effort_low};
    my $cl_high = $cfg->{vendors}{claude}{model_high};
    my $cl_eh   = $cfg->{vendors}{claude}{effort_high};

    my $logs_block = '';
    if ( $cfg->{logs} && defined $cfg->{logs}{dir} && $cfg->{logs}{dir} ne '' ) {
        $logs_block = "\n[logs]\ndir = $cfg->{logs}{dir}\n";
    }

    my $isolation_block = '';
    if ( $cfg->{isolation} && defined $cfg->{isolation}{agent_user} && $cfg->{isolation}{agent_user} ne '' ) {
        my $iso = $cfg->{isolation};
        $isolation_block = "\n[isolation]\nagent_user = $iso->{agent_user}\n";
        $isolation_block .= "agent_group = $iso->{agent_group}\n" if defined $iso->{agent_group} && $iso->{agent_group} ne '';
        $isolation_block .= "max_signs_per_turn = $iso->{max_signs_per_turn}\n" if defined $iso->{max_signs_per_turn};
    }

    my $signing_block = '';
    if ( $cfg->{signing} && $cfg->{signing}{format} ) {
        my $s = $cfg->{signing};
        $signing_block = "\n[signing]\nformat = $s->{format}\nkey = $s->{key}\n";
        $signing_block .= "passphrase_cmd = $s->{passphrase_cmd}\n" if defined $s->{passphrase_cmd};
    }

    return <<"CONF";
[roles]
implementer = $impl
reviewer    = $rev

[limits]
max_rounds        = $l->{max_rounds}
max_items         = $l->{max_items}
max_tries         = $l->{max_tries}
max_request_turns = $l->{max_request_turns}
retry_wait        = $l->{retry_wait}
min_quota_plan    = $l->{min_quota_plan}
min_quota_issue   = $l->{min_quota_issue}

[commands]
$allow_lines

[issues]
send_notes = $sn
$logs_block$isolation_block$signing_block
[vendor.antigravity]
$agy_comments
cmd        = $agy_cmd
$agy_low_line
$agy_high_line

[vendor.claude]
$claude_comments
cmd         = $cl_cmd
model_low   = $cl_low
effort_low  = $cl_el
model_high  = $cl_high
effort_high = $cl_eh
CONF
}

1;
