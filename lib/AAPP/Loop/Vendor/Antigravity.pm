package AAPP::Loop::Vendor::Antigravity;

use strict;
use warnings;
use utf8;
use v5.26;

use JSON::PP ();

# Usage     : my $argv = AAPP::Loop::Vendor::Antigravity->build_cmd(%opt)
# Purpose   : Builds the argv list for running `agy` as implementer or reviewer.
# Returns   : Arrayref of command arguments.
sub build_cmd
{
    my ( $class, %opt ) = @_;
    my $exe   = $opt{cmd}   // 'agy';
    my $role  = $opt{role}  // 'implementer';
    my $model = $opt{model} // '';

    my @cmd = ( $exe, '--no-server', '--input-format', 'text', '--output-format', 'stream-json' );
    push @cmd, '--model',    $model         if $model ne '';
    push @cmd, '--settings', $opt{settings} if defined $opt{settings} && $opt{settings} ne '';

    for my $dir ( @{ $opt{kit_dirs} // [] } ) {
        push @cmd, '--add-dir', $dir;
    }

    if ( $role eq 'reviewer' ) {
        push @cmd, '--mode',        'plan';
        push @cmd, '--json-schema', $opt{json_schema} if defined $opt{json_schema} && $opt{json_schema} ne '';
    } else {
        push @cmd, '--mode', 'accept-edits';
    }

    return \@cmd;
} ## end sub build_cmd

# Usage     : my $settings = AAPP::Loop::Vendor::Antigravity->build_settings(%opt)
# Purpose   : Builds the per-turn JSON settings hash for `agy` permission lists.
# Returns   : Hashref suitable for JSON::PP encoding.
sub build_settings
{
    my ( $class, %opt ) = @_;
    my $role = $opt{role} // 'implementer';

    my ( @allow, @deny );
    if ( $role eq 'reviewer' ) {
        @allow = ('read_file(*)');
        @deny  = ( 'command(*)', 'write_file(*)' );
    } else {
        for my $p ( @{ $opt{allow} // [] } ) {
            push @allow, "command($p)";
        }
    }

    return {
        toolPermission        => 'request-review',
        enableTerminalSandbox => JSON::PP::false,
        permissions           => {
            allow => \@allow,
            ask   => [],
            deny  => \@deny,
        },
    };
} ## end sub build_settings

# Usage     : my $event = AAPP::Loop::Vendor::Antigravity->parse_event($line)
# Purpose   : Decodes one stream-json line from `agy`.
# Returns   : Hashref event, or undef if not JSON.
sub parse_event
{
    my ( $class, $line ) = @_;
    return if !defined $line || $line !~ /^\s*\{/;
    my $ev = eval { JSON::PP->new->decode($line) };
    return $ev if ref $ev eq 'HASH';
    return;
}

# Usage     : my $res = AAPP::Loop::Vendor::Antigravity->parse_result(exit_code => $rc, stdout => $out, stderr => $err)
# Purpose   : Parses `agy` stream-json output into a normalized result hashref.
# Returns   : Hashref { ok, text, error, denied, account_error, model, tokens }.
sub parse_result
{
    my ( $class, %opt ) = @_;
    my $rc  = $opt{exit_code} // 1;
    my $out = $opt{stdout}    // '';
    my $err = $opt{stderr}    // '';

    my ( $last_result, @denied );
    my $model  = '';
    my $tokens = 0;

    for my $line ( split( /\r?\n/, $out ) ) {
        my $ev   = $class->parse_event($line) or next;
        my $kind = $ev->{event} // $ev->{type} // '';
        if ( $kind eq 'result' ) {
            $last_result = ( ref $ev->{result} eq 'HASH' ) ? $ev->{result} : $ev;
        }
        if ( ref $ev->{denied} eq 'ARRAY' ) {
            push @denied, @{ $ev->{denied} };
        }
        if ( $kind eq 'step_update' && ref $ev->{step_update} eq 'HASH' ) {
            my $su = $ev->{step_update};
            if ( ( $su->{state} // '' ) eq 'ERROR' && ref $su->{tool_info} eq 'HASH' ) {
                my $err_msg = $su->{tool_info}{error}{message} // '';
                if ( $err_msg =~ /permission check failed.*?"([^"]+)"/ ) {
                    push @denied, "cmd: $1";
                }
            }
        }
        if ( ref $ev->{init} eq 'HASH' && defined $ev->{init}{model} && $ev->{init}{model} ne '' ) {
            $model = $ev->{init}{model};
        } elsif ( defined $ev->{model} && $ev->{model} ne '' ) {
            $model = $ev->{model};
        }
        if ( ref $ev->{usage} eq 'HASH' ) {
            $tokens += ( $ev->{usage}{total_tokens} // 0 );
        }
    } ## end for my $line ( split( /\r?\n/...))

    require AAPP::Loop::Vendor;
    if ( !$last_result ) {
        my $msg = $err ne '' ? $err : 'no result event in agy output';
        return {
            ok            => 0,
            text          => '',
            error         => $msg,
            denied        => \@denied,
            account_error => AAPP::Loop::Vendor::is_account_error("$out\n$err"),
            model         => $model,
            tokens        => $tokens,
        };
    }

    if ( ref $last_result->{denied_actions} eq 'ARRAY' ) {
        for my $da ( @{ $last_result->{denied_actions} } ) {
            push @denied, ( ref $da eq 'HASH' ? ( $da->{display_name} // $da->{action} // 'denied' ) : $da );
        }
    }
    if ( ref $last_result->{usage} eq 'HASH' && $tokens == 0 ) {
        $tokens = $last_result->{usage}{total_tokens} // 0;
    }

    my $status = lc( $last_result->{status} // '' );
    my $text   = $last_result->{response} // $last_result->{result} // $last_result->{text} // '';
    my $emsg   = $last_result->{error}    // '';
    my $ok     = ( $rc == 0 && ( $status eq 'ok' || $status eq 'success' || $status eq '' ) && $emsg eq '' ) ? 1 : 0;

    if ( $ok && @denied && $text eq '' ) {
        $ok   = 0;
        $emsg = 'turn ended with no output after denied action(s): ' . join( ', ', @denied );
    } elsif ( !$ok && $emsg eq '' ) {
        $emsg = "agy exited $rc with status '$status'";
    }

    return {
        ok            => $ok,
        text          => $text,
        error         => $emsg,
        denied        => \@denied,
        account_error => ( !$ok && AAPP::Loop::Vendor::is_account_error("$emsg\n$err") ) ? 1 : 0,
        model         => $model,
        tokens        => $tokens,
    };
} ## end sub parse_result

# Usage     : my ($ok, $models, $err) = AAPP::Loop::Vendor::Antigravity->parse_models($stdout)
# Purpose   : Extracts validated model ids (first tab-separated field) from `agy models` stdout.
# Returns   : (1, \@ids, undef) or (0, undef, $error).
sub parse_models
{
    my ( $class, $stdout ) = @_;
    my @ids;
    for my $line ( split( /\r?\n/, $stdout // '' ) ) {
        next if $line =~ /^\s*$/;
        my ($id) = split( /\t/, $line, 2 );
        $id =~ s/^\s+|\s+$//g;
        next if $id !~ /^[a-z0-9][a-z0-9._-]*$/;
        push @ids, $id;
    }
    if ( !@ids ) {
        return ( 0, undef, 'agy models returned an empty model list' );
    }
    return ( 1, \@ids, undef );
} ## end sub parse_models

# Usage     : my $q = AAPP::Loop::Vendor::Antigravity->parse_quota($stdout, $model)
# Purpose   : Reads the 5-hour and weekly quota buckets from `agy usage --json`.
#             gemini-* models use gemini-5h/gemini-weekly; others use 3p-5h/3p-weekly.
# Returns   : Hashref { remaining_pct, weekly_exhausted, reset_at, unknown, bucket }.
sub parse_quota
{
    my ( $class, $stdout, $model ) = @_;
    my $data = eval { JSON::PP->new->decode( $stdout // '' ) };
    my @buckets;
    if ( ref $data eq 'HASH' ) {
        if ( ref $data->{command} eq 'HASH'
            && ref $data->{command}{data} eq 'HASH'
            && ref $data->{command}{data}{groups} eq 'ARRAY' )
        {
            for my $g ( @{ $data->{command}{data}{groups} } ) {
                push @buckets, @{ $g->{buckets} } if ref $g eq 'HASH' && ref $g->{buckets} eq 'ARRAY';
            }
        }
        elsif ( ref $data->{buckets} eq 'ARRAY' ) {
            @buckets = @{ $data->{buckets} };
        }
    }
    if ( !@buckets ) {
        return { unknown => 1, remaining_pct => undef, weekly_exhausted => 0, reset_at => undef };
    }

    my $prefix = ( defined $model && $model =~ /^gemini-/ ) ? 'gemini' : '3p';
    my $b5h    = "$prefix-5h";
    my $bwk    = "$prefix-weekly";

    my ( $found, $weekly_ex, $reset );
    for my $b (@buckets) {
        next if ref $b ne 'HASH';
        my $id = $b->{id} // '';
        if ( $id eq $b5h && defined $b->{remaining_fraction} ) {
            $found = int( $b->{remaining_fraction} * 100 + 0.5 );
            $reset = $b->{reset_time} // $b->{reset_at};
        } elsif ( $id eq $bwk && defined $b->{remaining_fraction} && $b->{remaining_fraction} <= 0 ) {
            $weekly_ex = 1;
            $reset //= $b->{reset_time} // $b->{reset_at};
        }
    }

    if ( !defined $found ) {
        return { unknown => 1, remaining_pct => undef, weekly_exhausted => $weekly_ex ? 1 : 0, reset_at => $reset, bucket => $b5h };
    }

    return {
        unknown          => 0,
        remaining_pct    => $found,
        weekly_exhausted => $weekly_ex ? 1 : 0,
        reset_at         => $reset,
        bucket           => $b5h,
    };
} ## end sub parse_quota

# Usage     : my ($ok, $err) = AAPP::Loop::Vendor::Antigravity->auth_status($cmd, $runner)
# Purpose   : Checks `agy login --status`.
# Returns   : (1, undef) if signed in, or (0, $error).
sub auth_status
{
    my ( $class, $cmd, $runner ) = @_;
    my $res = $runner->( cmd => [ $cmd, 'login', '--status' ] );
    return ( 1, undef ) if $res->{exit_code} == 0;
    return ( 0, "antigravity is not signed in (run '$cmd login')" );
}

1;
