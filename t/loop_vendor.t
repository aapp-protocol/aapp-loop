#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use v5.26;

use JSON::PP ();
use Test::More;

BEGIN
{
    use_ok('AAPP::Loop::Vendor');
    use_ok('AAPP::Loop::Vendor::Antigravity');
    use_ok('AAPP::Loop::Vendor::Claude');
}

subtest 'Vendor lookup by name' => sub
{
    my $agy = AAPP::Loop::Vendor::get('antigravity');
    ok( $agy, 'antigravity vendor found' );
    my $cl = AAPP::Loop::Vendor::get('claude');
    ok( $cl,                                 'claude vendor found' );
    ok( !AAPP::Loop::Vendor::get('unknown'), 'unknown vendor returns undef' );
};

subtest 'Antigravity command building' => sub
{
    my $v    = AAPP::Loop::Vendor::get('antigravity');
    my $impl = $v->build_cmd(
        cmd      => 'agy',
        role     => 'implementer',
        model    => 'test-agy-low',
        settings => '/tmp/s.json',
        kit_dirs => [ '/repo/.plans', '/repo/.agents' ],
        allow    => [ 'aapp commit',  'git status' ],
        prompt   => 'do task 1.1',
    );
    my $joined = join( ' ', @$impl );
    like( $joined, qr/--mode accept-edits/,        'implementer uses accept-edits' );
    like( $joined, qr/--model test-agy-low/,       'uses configured model' );
    like( $joined, qr/--settings \/tmp\/s\.json/,  'passes settings file' );
    like( $joined, qr/--add-dir \/repo\/\.plans/,  'adds .plans dir' );
    like( $joined, qr/--add-dir \/repo\/\.agents/, 'adds .agents dir' );
    like( $joined, qr/--input-format text/, 'reads prompt from stdin without ARG_MAX limit' );
    unlike( $joined, qr/-p=do task/, 'does not put prompt in argv' );

    my $settings = $v->build_settings( role => 'implementer', allow => [ 'aapp commit', 'git log' ] );
    is_deeply( $settings->{permissions}{allow}, [ 'command(aapp commit)', 'command(git log)' ], 'agy allow rules use command(<prefix>) without trailing wildcard' );

    my $rev = $v->build_cmd(
        cmd         => 'agy',
        role        => 'reviewer',
        model       => 'test-agy-high',
        settings    => '/tmp/sr.json',
        kit_dirs    => ['/repo/.plans'],
        json_schema => '{"type":"object"}',
    );
    my $rjoined = join( ' ', @$rev );
    like( $rjoined, qr/--mode plan/,   'reviewer uses plan mode' );
    like( $rjoined, qr/--json-schema/, 'reviewer passes json-schema' );
}; ## end 'Antigravity command building' => sub

subtest 'Antigravity parsing: models, result, errors, quota' => sub
{
    my $v = AAPP::Loop::Vendor::get('antigravity');

    my ( $mok, $models, $merr ) = $v->parse_models("gemini-2.5-flash\tGemini Flash\nclaude-sonnet-4\tClaude Sonnet\n");
    ok( $mok, 'parses agy models output' ) or diag($merr);
    is_deeply( $models, [ 'gemini-2.5-flash', 'claude-sonnet-4' ], 'first tab field extracted' );

    my ( $eok, undef, $eerr ) = $v->parse_models("");
    ok( !$eok, 'empty model list refused' );

    my $stream = join( "\n",
        JSON::PP::encode_json( { type => 'assistant', message => 'working' } ),
        JSON::PP::encode_json( { type => 'result',    status  => 'error', error => 'denied command', denied => ['rm'] } ),
    );
    my $res = $v->parse_result( exit_code => 0, stdout => $stream );
    ok( !$res->{ok}, 'status=error with exit 0 is not ok' );
    like( $res->{error}, qr/denied/, 'records error' );

    my $verdict_json = JSON::PP::encode_json(
        {
            commit       => 'abc123',
            verdict      => 'clean',
            findings     => [],
            declines     => [],
            design_notes => []
        }
    );
    my $vstream = JSON::PP::encode_json( { type => 'result', status => 'ok', result => $verdict_json } );
    my $vres    = $v->parse_result( exit_code => 0, stdout => $vstream );
    ok( $vres->{ok}, 'valid result ok' );
    is( $vres->{text}, $verdict_json, 'extracts result text' );

    my $real_stream = join(
        "\n",
        JSON::PP::encode_json( { event => 'init', init => { model => 'gemini-helium-medium' } } ),
        JSON::PP::encode_json(
            {
                event  => 'result',
                result => {
                    status         => 'SUCCESS',
                    response       => '',
                    usage          => { total_tokens => 123 },
                    denied_actions => [ { action => 'command', display_name => 'Bash' } ],
                }
            }
        ),
    );
    my $rres = $v->parse_result( exit_code => 0, stdout => $real_stream );
    ok( !$rres->{ok}, 'real agy empty response with denied_actions is not ok' );
    is( $rres->{model},  'gemini-helium-medium', 'extracts model from init event' );
    is( $rres->{tokens}, 123,                    'extracts tokens from result usage' );
    like( $rres->{error}, qr/Bash/, 'error names denied action' );

    my $utf8_stream = '{"event":"result","result":{"status":"SUCCESS","response":"P-1 is 🏁 Implemented","usage":{"total_tokens":50}}}';
    my $ures = $v->parse_result( exit_code => 0, stdout => $utf8_stream );
    ok( $ures->{ok}, 'parses decoded UTF-8 characters (emoji) in result event' ) or diag( $ures->{error} );
    like( $ures->{text}, qr/Implemented/, 'preserves response text with emoji' );

    my $usage_json = JSON::PP::encode_json(
        {
            buckets => [
                { id => 'gemini-5h',     remaining_fraction => 0.42, reset_at => '2026-12-28T22:00:00Z' },
                { id => '3p-5h',         remaining_fraction => 0.12, reset_at => '2026-12-28T22:00:00Z' },
                { id => 'gemini-weekly', remaining_fraction => 0.0,  reset_at => '2026-12-30T00:00:00Z' },
            ]
        }
    );
    my $q_gem = $v->parse_quota( $usage_json, 'gemini-2.5-flash' );
    is( $q_gem->{remaining_pct},    42, 'gemini uses gemini-5h bucket' );
    is( $q_gem->{weekly_exhausted}, 1,  'reports exhausted weekly window' );
    my $q_3p = $v->parse_quota( $usage_json, 'claude-sonnet-4' );
    is( $q_3p->{remaining_pct}, 12, 'non-gemini uses 3p-5h bucket' );
    my $q_unk = $v->parse_quota( '{}', 'gemini-2.5-flash' );
    ok( $q_unk->{unknown}, 'unknown quota marked unknown' );

    my $real_usage = JSON::PP::encode_json( {
        command => {
            name => 'usage',
            data => {
                groups => [
                    { buckets => [
                        { id => 'gemini-weekly', remaining_fraction => 0.927, reset_time => '2027-01-03T03:23:58Z' },
                        { id => 'gemini-5h',     remaining_fraction => 0.905, reset_time => '2026-12-29T05:33:07Z' },
                    ] },
                    { buckets => [
                        { id => '3p-weekly', remaining_fraction => 1 },
                        { id => '3p-5h',     remaining_fraction => 1 },
                    ] },
                ],
            },
        },
    } );
    my $rq = $v->parse_quota( $real_usage, 'gemini-4-neon-medium' );
    is( $rq->{unknown}, 0, 'real agy usage --json is parsed' );
    is( $rq->{remaining_pct}, 91, 'reads gemini-5h remaining_fraction from command.data.groups' );
    is( $rq->{reset_at}, '2026-12-29T05:33:07Z', 'reads reset_time from real agy usage' );
}; ## end 'Antigravity parsing: models, result, errors, quota' => sub

subtest 'Claude command building and parsing' => sub
{
    my $v    = AAPP::Loop::Vendor::get('claude');
    my $impl = $v->build_cmd(
        cmd      => 'claude',
        role     => 'implementer',
        model    => 'sonnet',
        effort   => 'medium',
        kit_dirs => [ '/repo/.plans', '/repo/.agents' ],
        allow    => [ 'aapp commit',  'git status' ],
    );
    my $joined = join( ' ', @$impl );
    like( $joined, qr/--permission-mode acceptEdits/, 'implementer uses acceptEdits' );
    like( $joined, qr/--allowedTools/,                'passes allowedTools' );
    like( $joined, qr/--effort medium/,               'passes effort' );
    like( $joined, qr/--no-session-persistence/,      'no session persistence' );

    my $rev = $v->build_cmd(
        cmd         => 'claude',
        role        => 'reviewer',
        model       => 'opus',
        effort      => 'medium',
        kit_dirs    => ['/repo/.plans'],
        json_schema => '{"type":"object"}',
    );
    my $rjoined = join( ' ', @$rev );
    like( $rjoined, qr/--permission-mode plan/, 'reviewer uses plan mode' );
    like( $rjoined, qr/--tools Read,Grep,Glob/, 'reviewer tools restricted' );
    like( $rjoined, qr/--json-schema/,          'reviewer passes json-schema' );

    my $stream = join(
        "\n",
        JSON::PP::encode_json(
            {
                type            => 'rate_limit_event',
                rate_limit_info => {
                    unifiedWindows => {
                        five_hour => { utilization => 0.72, resetsAt => 1798506600 },
                        seven_day => { utilization => 0.28, resetsAt => 1798858800 },
                    }
                }
            }
        ),
        JSON::PP::encode_json(
            {
                type     => 'result',
                is_error => JSON::PP::true,
                result   => 'Not logged in',
            }
        ),
    );
    my $res = $v->parse_result( exit_code => 0, stdout => $stream );
    ok( !$res->{ok},           'is_error with exit 0 is not ok' );
    ok( $res->{account_error}, 'signed out flagged as account_error' );
    is( $res->{quota}{remaining_pct}, 28, 'unifiedWindows five_hour utilization converted to remaining_pct' );
    is( $res->{quota}{reset_at}, 1798506600, 'reads resetsAt from unifiedWindows' );

    my $mstream = JSON::PP::encode_json(
        {
            type       => 'result',
            is_error   => JSON::PP::false,
            result     => 'ok',
            modelUsage => { 'claude-opus-4-6' => { inputTokens => 10 } },
        }
    );
    my $mres = $v->parse_result( exit_code => 0, stdout => $mstream );
    is( $mres->{model}, 'claude-opus-4-6', 'reads real model id from modelUsage' );
}; ## end 'Claude command building and parsing' => sub

done_testing();
