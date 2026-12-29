#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use v5.26;

use Cwd        ();
use File::Spec ();
use File::Temp qw(tempdir);
use Test::More;

BEGIN {
    use_ok('AAPP::Loop::Kit');
    use_ok('AAPP::Loop::Signing');
    AAPP::Loop::Kit::load_kit();
}

my $ROOT = Cwd::realpath( File::Spec->catdir( File::Spec->rel2abs(__FILE__), '..', '..' ) );

sub run_git
{
    my ( $dir, $env, @args ) = @_;
    local %ENV = %ENV;
    if ($env) {
        $ENV{$_} = $env->{$_} for keys %$env;
    }
    my $pid = open( my $fh, '-|' );
    die "fork: $!" unless defined $pid;
    if ( $pid == 0 ) {
        chdir($dir) or die "chdir $dir: $!";
        open( STDERR, '>&', \*STDOUT );
        exec( 'git', @args );
        die "exec git: $!";
    }
    my $out = do { local $/; <$fh> } // '';
    close($fh);
    return ( $? >> 8, $out );
}

sub make_repo
{
    my ( $dir, %opt ) = @_;
    mkdir($dir) or die "mkdir $dir: $!";
    my ($rc) = run_git( $dir, undef, 'init', '-b', 'main' );
    die "git init failed" if $rc != 0;
    run_git( $dir, undef, 'config', 'user.name',  'Test User' );
    run_git( $dir, undef, 'config', 'user.email', 'test@example.com' );
    run_git( $dir, undef, 'config', 'commit.gpgsign', $opt{gpgsign} ? 'true' : 'false' );
    open( my $fh, '>', "$dir/a.txt" ) or die $!;
    print {$fh} "hello\n";
    close($fh);
    run_git( $dir, undef, 'add', 'a.txt' );
    run_git( $dir, undef, '-c', 'commit.gpgsign=false', 'commit', '-m', 'init' );
    return $dir;
}

subtest 'Repository that does not sign needs no signing section' => sub {
    my $tmp  = tempdir( CLEANUP => 1 );
    my $repo = make_repo( "$tmp/repo", gpgsign => 0 );
    my ( $ok, $env, $err ) = AAPP::Loop::Signing::prepare( repo => $repo, config => {} );
    ok( $ok, 'no signing needed when commit.gpgsign is off' ) or diag($err);
    is_deeply( $env, {}, 'empty env returned' );
};

subtest 'Repository that signs refuses missing signing section and bad ssh keys' => sub {
    my $tmp  = tempdir( CLEANUP => 1 );
    my $repo = make_repo( "$tmp/repo", gpgsign => 1 );

    my ( $ok, undef, $err ) = AAPP::Loop::Signing::prepare( repo => $repo, config => {} );
    ok( !$ok, 'missing [signing] refused when commit.gpgsign=true' );
    like( $err, qr/signing/i, 'error mentions signing' );

    my $in_repo_key = "$repo/id_ed25519";
    open( my $fh, '>', $in_repo_key ) or die $!;
    print {$fh} "fake";
    close($fh);
    chmod( 0600, $in_repo_key );

    ( $ok, undef, $err ) = AAPP::Loop::Signing::prepare(
        repo   => $repo,
        config => { format => 'ssh', key => $in_repo_key },
    );
    ok( !$ok, 'ssh key inside repository refused' );

    my $open_key = "$tmp/open_key";
    open( $fh, '>', $open_key ) or die $!;
    print {$fh} "fake";
    close($fh);
    chmod( 0644, $open_key );

    ( $ok, undef, $err ) = AAPP::Loop::Signing::prepare(
        repo   => $repo,
        config => { format => 'ssh', key => $open_key },
    );
    ok( !$ok, 'ssh key readable by others refused' );
};

subtest 'SSH key without passphrase and with passphrase_cmd' => sub {
    my $has_ssh_keygen = system('command -v ssh-keygen >/dev/null 2>&1') == 0;
    plan skip_all => 'ssh-keygen not available' unless $has_ssh_keygen;

    my $tmp  = tempdir( CLEANUP => 1 );
    my $repo = make_repo( "$tmp/repo", gpgsign => 1 );
    my $key  = "$tmp/loop_ed25519";
    is( system( 'ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-C', 'loop-test', '-f', $key ), 0, 'generated ssh key' );
    chmod( 0600, $key );

    my ( $ok, $env, $err ) = AAPP::Loop::Signing::prepare(
        repo    => $repo,
        config  => { format => 'ssh', key => $key },
        libexec => "$ROOT/libexec",
    );
    ok( $ok, 'ssh prepare ok' ) or diag($err);

    my ($head_before) = ( run_git( $repo, undef, 'rev-parse', 'HEAD' ) )[1];
    my ( $tok, $terr ) = AAPP::Loop::Signing::test_signature( repo => $repo, env => $env );
    ok( $tok, 'test_signature succeeds for ssh key without passphrase' ) or diag($terr);
    my ($head_after) = ( run_git( $repo, undef, 'rev-parse', 'HEAD' ) )[1];
    is( $head_after, $head_before, 'test_signature leaves HEAD unchanged' );

    # Commit with env
    open( my $fh, '>>', "$repo/a.txt" ) or die $!;
    print {$fh} "signed\n";
    close($fh);
    run_git( $repo, undef, 'add', 'a.txt' );
    my ( $crc, $cout ) = run_git( $repo, $env, 'commit', '-m', 'signed commit' );
    is( $crc, 0, 'signed commit succeeded' ) or diag($cout);
    my ( $src, $sig ) = run_git( $repo, undef, 'log', '-1', '--format=%G?' );
    chomp $sig;
    # git returns 'N' without allowedSignersFile or 'U'/'G' with it; key is checking signature header exists
    my ( $prc, $raw ) = run_git( $repo, undef, 'cat-file', 'commit', 'HEAD' );
    like( $raw, qr/^gpgsig /m, 'commit carries ssh signature' );

    # Passphrase-protected ssh key
    my $secret = 's3cr3t-passphrase-for-test';
    my $pkey   = "$tmp/loop_pw_ed25519";
    is( system( 'ssh-keygen', '-q', '-t', 'ed25519', '-N', $secret, '-C', 'loop-pw', '-f', $pkey ), 0, 'generated passphrase ssh key' );
    chmod( 0600, $pkey );

    # Without passphrase_cmd -> must fail immediately
    ( $ok, my $env_nopw, $err ) = AAPP::Loop::Signing::prepare(
        repo    => $repo,
        config  => { format => 'ssh', key => $pkey },
        libexec => "$ROOT/libexec",
    );
    ok( $ok, 'prepare accepts passphrase key config' ) or diag($err);
    my ( $tok_fail, $terr_fail ) = AAPP::Loop::Signing::test_signature( repo => $repo, env => $env_nopw );
    ok( !$tok_fail, 'passphrase key without passphrase_cmd fails at once' );
    unlike( $terr_fail // '', qr/\Q$secret\E/, 'secret not in error message' );

    # With passphrase_cmd printing secret -> succeeds
    my $pw_script = "$tmp/pw.sh";
    open( $fh, '>', $pw_script ) or die $!;
    print {$fh} "#!/bin/sh\nprintf '%s\\n' '$secret'\n";
    close($fh);
    chmod( 0700, $pw_script );

    ( $ok, my $env_pw, $err ) = AAPP::Loop::Signing::prepare(
        repo    => $repo,
        config  => { format => 'ssh', key => $pkey, passphrase_cmd => $pw_script },
        libexec => "$ROOT/libexec",
    );
    ok( $ok, 'prepare with passphrase_cmd ok' ) or diag($err);
    my ( $tok_pw, $terr_pw ) = AAPP::Loop::Signing::test_signature( repo => $repo, env => $env_pw );
    ok( $tok_pw, 'test_signature succeeds with passphrase_cmd' ) or diag($terr_pw);
    unlike( $terr_pw // '', qr/\Q$secret\E/, 'secret not in output' );
    for my $k ( keys %$env_pw ) {
        unlike( $env_pw->{$k}, qr/\Q$secret\E/, "secret not in env $k" );
    }

    # Failing passphrase_cmd -> fails at once
    my $bad_pw = "$tmp/bad_pw.sh";
    open( $fh, '>', $bad_pw ) or die $!;
    print {$fh} "#!/bin/sh\nexit 1\n";
    close($fh);
    chmod( 0700, $bad_pw );
    ( $ok, my $env_badpw ) = AAPP::Loop::Signing::prepare(
        repo    => $repo,
        config  => { format => 'ssh', key => $pkey, passphrase_cmd => $bad_pw },
        libexec => "$ROOT/libexec",
    );
    my ( $tok_badpw, $terr_badpw ) = AAPP::Loop::Signing::test_signature( repo => $repo, env => $env_badpw );
    ok( !$tok_badpw, 'failing passphrase_cmd fails test_signature' );
    unlike( $terr_badpw // '', qr/\Q$secret\E/, 'secret not in error' );
};

subtest 'proxy_env and isolated_env strip secrets and set safe.directory' => sub {
    my $iso = AAPP::Loop::Signing::isolated_env();
    is( $iso->{GIT_CONFIG_COUNT}, 1, 'isolated_env sets 1 git config entry' );
    is( $iso->{GIT_CONFIG_KEY_0}, 'safe.directory', 'isolated_env sets safe.directory' );
    is( $iso->{GIT_CONFIG_VALUE_0}, '*', 'isolated_env sets safe.directory=*' );
    for my $secret_k (qw(AAPP_LOOP_PASSPHRASE_CMD AAPP_LOOP_PASSPHRASE_BIN AAPP_LOOP_SIGN_SOCK SSH_AUTH_SOCK SSH_ASKPASS GPG_AGENT_INFO)) {
        ok( exists $iso->{$secret_k} && !defined $iso->{$secret_k}, "isolated_env clears $secret_k" );
    }

    my $penv = AAPP::Loop::Signing::proxy_env( format => 'ssh', socket_path => '/tmp/s.sock', libexec => "$ROOT/libexec" );
    is( $penv->{AAPP_LOOP_SIGN_SOCK}, '/tmp/s.sock', 'proxy_env sets socket path' );
    is( $penv->{GIT_CONFIG_VALUE_0}, 'aapp-loop-sign-proxy', 'proxy_env uses non-secret placeholder key' );
    is( $penv->{GIT_CONFIG_KEY_2}, 'gpg.ssh.program', 'proxy_env sets gpg.ssh.program for ssh' );
    like( $penv->{GIT_CONFIG_VALUE_2}, qr/sign-client$/, 'proxy_env points to libexec/sign-client' );
    ok( exists $penv->{AAPP_LOOP_PASSPHRASE_CMD} && !defined $penv->{AAPP_LOOP_PASSPHRASE_CMD}, 'proxy_env clears passphrase cmd' );
};

done_testing();
