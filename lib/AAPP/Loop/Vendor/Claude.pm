package AAPP::Loop::Vendor::Claude;

use strict;
use warnings;
use utf8;
use v5.26;

use JSON::PP ();

# Usage     : my $argv = AAPP::Loop::Vendor::Claude->build_cmd(%opt)
# Purpose   : Builds the argv list for running `claude` as implementer or reviewer.
# Returns   : Arrayref of command arguments.
sub build_cmd
{
    my ( $class, %opt ) = @_;
    my $exe    = $opt{cmd}    // 'claude';
    my $role   = $opt{role}   // 'implementer';
    my $model  = $opt{model}  // '';
    my $effort = $opt{effort} // '';

    my @cmd = (
        $exe,
        '-p',
        '--output-format', 'stream-json',
        '--verbose',
        '--setting-sources', 'project',
        '--no-session-persistence',
    );
    push @cmd, '--model',  $model  if $model ne '';
    push @cmd, '--effort', $effort if $effort ne '';

    for my $dir ( @{ $opt{kit_dirs} // [] } ) {
        push @cmd, '--add-dir', $dir;
    }

    if ( $role eq 'reviewer' ) {
        push @cmd, '--permission-mode', 'plan';
        push @cmd, '--tools', 'Read,Grep,Glob';
        push @cmd, '--json-schema', $opt{json_schema} if defined $opt{json_schema} && $opt{json_schema} ne '';
    }
    else {
        push @cmd, '--permission-mode', 'acceptEdits';
        my @allowed = map { "Bash($_ *)" } @{ $opt{allow} // [] };
        push @cmd, '--allowedTools', @allowed if @allowed;
    }

    return \@cmd;
}

# Usage     : my $event = AAPP::Loop::Vendor::Claude->parse_event($line)
# Purpose   : Decodes one stream-json line from `claude`.
# Returns   : Hashref event, or undef if not JSON.
sub parse_event
{
    my ( $class, $line ) = @_;
    return if !defined $line || $line !~ /^\s*\{/;
    my $ev = eval { JSON::PP->new->decode($line) };
    return $ev if ref $ev eq 'HASH';
    return;
}

# Usage     : my $res = AAPP::Loop::Vendor::Claude->parse_result(exit_code => $rc, stdout => $out, stderr => $err)
# Purpose   : Parses `claude` stream-json output into a normalized result hashref.
# Returns   : Hashref { ok, text, error, denied, account_error, model, tokens, quota }.
sub parse_result
{
    my ( $class, %opt ) = @_;
    my $rc  = $opt{exit_code} // 1;
    my $out = $opt{stdout}    // '';
    my $err = $opt{stderr}    // '';

    my ( $last_result, $quota, @denied );
    my $model  = '';
    my $tokens = 0;

    for my $line ( split( /\r?\n/, $out ) ) {
        my $ev = $class->parse_event($line) or next;
        my $type = $ev->{type} // '';
        if ( $type eq 'rate_limit_event' && ref $ev->{rate_limit_info} eq 'HASH' ) {
            my $info = $ev->{rate_limit_info};
            my $win  = ref $info->{unifiedWindows} eq 'HASH' ? $info->{unifiedWindows} : $info;
            my $fh   = $win->{five_hour};
            my $sd   = $win->{seven_day};
            if ( ref $fh eq 'HASH' && defined $fh->{utilization} ) {
                my $rem = int( ( 1 - $fh->{utilization} ) * 100 + 0.5 );
                $rem = 0 if $rem < 0;
                $quota = {
                    unknown          => 0,
                    remaining_pct    => $rem,
                    weekly_exhausted => ( ref $sd eq 'HASH' && defined $sd->{utilization} && $sd->{utilization} >= 1 ) ? 1 : 0,
                    reset_at         => ( $fh->{resetsAt} // $fh->{resets_at} ),
                    bucket           => 'five_hour',
                };
            }
        }
        elsif ( $type eq 'result' ) {
            $last_result = $ev;
        }
    }

    require AAPP::Loop::Vendor;
    if ( !$last_result ) {
        my $msg = $err ne '' ? $err : 'no result event in claude output';
        return {
            ok            => 0,
            text          => '',
            error         => $msg,
            denied        => \@denied,
            account_error => AAPP::Loop::Vendor::is_account_error("$out\n$err"),
            model         => $model,
            tokens        => $tokens,
            quota         => $quota,
        };
    }

    if ( ref $last_result->{modelUsage} eq 'HASH' ) {
        my @keys = sort keys %{ $last_result->{modelUsage} };
        $model = $keys[0] if @keys;
        for my $k (@keys) {
            my $u = $last_result->{modelUsage}{$k};
            if ( ref $u eq 'HASH' ) {
                $tokens += ( $u->{inputTokens} // 0 ) + ( $u->{outputTokens} // 0 );
            }
        }
    }

    my $is_error = $last_result->{is_error} ? 1 : 0;
    my $text     = $last_result->{result} // '';
    my $ok       = ( $rc == 0 && !$is_error ) ? 1 : 0;
    my $emsg     = $ok ? '' : ( $text ne '' ? $text : "claude exited $rc with error" );

    return {
        ok            => $ok,
        text          => $text,
        error         => $emsg,
        denied        => \@denied,
        account_error => ( !$ok && AAPP::Loop::Vendor::is_account_error("$emsg\n$err") ) ? 1 : 0,
        model         => $model,
        tokens        => $tokens,
        quota         => $quota,
    };
}

# Usage     : my ($ok, $err) = AAPP::Loop::Vendor::Claude->auth_status($cmd, $runner)
# Purpose   : Checks `claude auth status`.
# Returns   : (1, undef) if signed in, or (0, $error).
sub auth_status
{
    my ( $class, $cmd, $runner ) = @_;
    my $res = $runner->( cmd => [ $cmd, 'auth', 'status' ] );
    return ( 1, undef ) if $res->{exit_code} == 0;
    return ( 0, "claude is not signed in (run '$cmd auth login')" );
}

1;
