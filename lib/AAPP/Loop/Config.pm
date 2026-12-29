package AAPP::Loop::Config;

use strict;
use warnings;
use utf8;
use v5.26;

use File::Spec ();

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
    commands             => { allow => 1 },
    issues               => { send_notes => 1 },
    signing              => { format => 1, key => 1, passphrase_cmd => 1 },
    'vendor.antigravity' => { cmd => 1, model_low => 1, model_high => 1 },
    'vendor.claude'      => { cmd => 1, model_low => 1, effort_low => 1, model_high => 1, effort_high => 1 },
);

my @REQUIRED_SECTIONS = qw(roles limits commands issues vendor.antigravity vendor.claude);

# Usage     : my $path = AAPP::Loop::Config::default_path()
# Purpose   : Returns the default system loop.conf path using AAPP::Loop::Kit::sys_conf_dir.
# Returns   : Absolute path to loop.conf.
sub default_path
{
    require AAPP::Loop::Kit;
    return File::Spec->catfile( AAPP::Loop::Kit::sys_conf_dir(), 'loop.conf' );
}

# Usage     : my ($ok, $cfg, $err) = AAPP::Loop::Config::load($path, explicit => 0|1)
# Purpose   : Reads, validates ownership (for default path), parses and strictly validates loop.conf.
#             Fail closed on any missing/unknown key, invalid value, ceiling breach or unsafe allow.
# Returns   : (1, \%cfg, undef) on success, or (0, undef, $error).
sub load
{
    my ( $path, %opt ) = @_;
    my $explicit = $opt{explicit} ? 1 : 0;
    $path = default_path() if !defined $path || $path eq '';

    if ( !-f $path || !-r $path ) {
        return ( 0, undef, "config file '$path': missing or unreadable" );
    }

    if ( !$explicit ) {
        my @st = stat($path);
        return ( 0, undef, "config file '$path': cannot stat: $!" ) unless @st;
        my ( $mode, $uid ) = @st[ 2, 4 ];
        if ( $uid != 0 ) {
            return ( 0, undef, "config file '$path': must be owned by root" );
        }
        if ( $mode & 0022 ) {
            return ( 0, undef, "config file '$path': must not be writable by group or others" );
        }
    }

    my ( $pok, $raw, $perr ) = _parse_ini($path);
    return ( 0, undef, $perr ) if !$pok;

    return _validate( $path, $raw, $explicit );
}

# Usage     : my ($ok, $raw, $err) = _parse_ini($path)
# Purpose   : Parses loop.conf INI sections and key=value lines; keeps repeated `allow` lines.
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

        if ( $section eq 'commands' && $key eq 'allow' ) {
            push @{ $data{commands}{allow} }, $val;
        }
        else {
            $data{$section}{$key} = $val;
        }
    }

    close($fh);
    return ( 1, \%data, undef );
}

# Usage     : my ($ok, $cfg, $err) = _validate($path, \%raw, $explicit)
# Purpose   : Enforces required sections/keys, integer ceilings, role tier rules, boolean parsing,
#             forbidden allow prefixes and optional [signing] validation.
# Returns   : (1, \%cfg, undef) or (0, undef, $error).
sub _validate
{
    my ( $path, $raw, $explicit ) = @_;

    for my $sec (@REQUIRED_SECTIONS) {
        if ( !exists $raw->{$sec} ) {
            return ( 0, undef, "config file '$path': missing section [$sec]" );
        }
        for my $key ( sort keys %{ $SECTION_KEYS{$sec} } ) {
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
        explicit => $explicit,
        roles    => \%roles,
        limits   => \%limits,
        commands => { allow => [ @{ $raw->{commands}{allow} } ] },
        issues   => { send_notes => $send_notes },
        signing  => $signing,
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
# Purpose   : Builds a complete proposed loop.conf text keeping existing choices/limits,
#             listing available model ids as comments and marking any missing model.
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

    my $impl = $cfg ? $cfg->{roles}{implementer}{raw} : '';
    my $rev  = $cfg ? $cfg->{roles}{reviewer}{raw}    : '';

    my $l = $cfg ? $cfg->{limits} : {
        max_rounds        => 2,
        max_items         => 5,
        max_tries         => 3,
        max_request_turns => 3,
        retry_wait        => 60,
        min_quota_plan    => 30,
        min_quota_issue   => 15,
    };

    my $allow_lines = $cfg
        ? join( "\n", map { "allow = $_" } @{ $cfg->{commands}{allow} } )
        : join( "\n",
            'allow = aapp commit',
            'allow = aapp plan commit',
            'allow = aapp plan status',
            'allow = aapp help',
            'allow = aapp review fix',
            'allow = aapp amend request',
            'allow = aapp amend status',
            'allow = aapp amend deviation',
            'allow = aapp amend withdraw',
            'allow = aapp issue log',
            'allow = aapp issue hotfix',
            'allow = git add',
            'allow = git status',
            'allow = git diff',
            'allow = git show',
            'allow = git log',
            'allow = prove',
        );

    my $sn = ( $cfg && $cfg->{issues}{send_notes} ) ? 'true' : 'false';

    my $agy_cmd       = $cfg ? $cfg->{vendors}{antigravity}{cmd}        : 'agy';
    my $agy_low       = $cfg ? $cfg->{vendors}{antigravity}{model_low}  : ( $agy_avail->[0] // '<id from: aapp-loop models>' );
    my $agy_high      = $cfg ? $cfg->{vendors}{antigravity}{model_high} : ( $agy_avail->[-1] // '<id from: aapp-loop models>' );
    my $agy_low_line  = ( $cfg && !$agy_set{$agy_low} ? "# MISSING: $agy_low\n" : '' ) . "model_low  = $agy_low";
    my $agy_high_line = ( $cfg && !$agy_set{$agy_high} ? "# MISSING: $agy_high\n" : '' ) . "model_high = $agy_high";

    my $cl_cmd  = $cfg ? $cfg->{vendors}{claude}{cmd}         : 'claude';
    my $cl_low  = $cfg ? $cfg->{vendors}{claude}{model_low}   : 'sonnet';
    my $cl_el   = $cfg ? $cfg->{vendors}{claude}{effort_low}  : 'medium';
    my $cl_high = $cfg ? $cfg->{vendors}{claude}{model_high}  : 'opus';
    my $cl_eh   = $cfg ? $cfg->{vendors}{claude}{effort_high} : 'medium';

    my $signing_block = '';
    if ( $cfg && $cfg->{signing} && $cfg->{signing}{format} ) {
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
$signing_block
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
