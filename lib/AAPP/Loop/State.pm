package AAPP::Loop::State;

use strict;
use warnings;
use utf8;
use v5.26;

use File::Path ();
use File::Spec ();
use JSON::PP   ();
use POSIX      ();

# Usage     : my $state = AAPP::Loop::State->new(root => $repo_root)
# Purpose   : Manages local loop records under .plans/pickup/scratch/loop/ (events.jsonl,
#             per-item state files, raw turn outputs) and the end-of-run summary.
# Returns   : Blessed AAPP::Loop::State object.
sub new
{
    my ( $class, %opt ) = @_;
    my $root = $opt{root} or die "AAPP::Loop::State->new: root required";
    my $dir  = File::Spec->catdir( $root, '.plans', 'pickup', 'scratch', 'loop' );
    File::Path::make_path( $dir, File::Spec->catdir( $dir, 'turns' ) );
    return bless {
        root         => $root,
        dir          => $dir,
        events_file  => File::Spec->catfile( $dir, 'events.jsonl' ),
        turns_dir    => File::Spec->catdir( $dir, 'turns' ),
        items        => [],
        kit_log_warn => 0,
    }, $class;
}

my @KEY_ORDER = qw(ts event id type role round try vendor model ok outcome exit_code duration_s tokens);
my %KEY_RANK  = map { $KEY_ORDER[$_] => $_ } 0 .. $#KEY_ORDER;

# Usage     : $state->event($type, %fields)
# Purpose   : Appends one JSON line to events.jsonl with stable leading key order
#             (ts, event, id, type, role, round, try, ...) for fast text/human scanning,
#             and best-effort forwards to AAPP::Logger.
# Returns   : 1.
sub event
{
    my ( $self, $type, %fields ) = @_;
    require AAPP::JSON;
    my $ts = AAPP::JSON::utc_now();
    my %rec = ( ts => $ts, event => $type, %fields );
    # Never record issue notes in events.jsonl.
    delete $rec{notes};
    delete $rec{note_text};

    my $json = JSON::PP->new->utf8->sort_by(
        sub {
            my $ra = exists $KEY_RANK{$JSON::PP::a} ? $KEY_RANK{$JSON::PP::a} : 999;
            my $rb = exists $KEY_RANK{$JSON::PP::b} ? $KEY_RANK{$JSON::PP::b} : 999;
            return $ra <=> $rb || $JSON::PP::a cmp $JSON::PP::b;
        }
    );
    my $line = $json->encode( \%rec ) . "\n";
    if ( open( my $fh, '>>:raw', $self->{events_file} ) ) {
        print {$fh} $line;
        close($fh);
    }
    else {
        warn "aapp-loop: warning: cannot append to '$self->{events_file}': $!\n";
    }

    # Forward to the kit's log when loaded; an unwritable kit log only warns once.
    if ( eval { require AAPP::Logger; 1 } ) {
        eval { AAPP::Logger::log_event( 'loop', $type, \%rec ); 1 };
        if ( $@ && !$self->{kit_log_warn} ) {
            $self->{kit_log_warn} = 1;
            warn "aapp-loop: warning: kit log write failed: $@\n";
        }
    }
    return 1;
}

# Usage     : my $path = $state->state_path($item_key)
# Purpose   : Returns the path to an open item's state JSON file.
# Returns   : Absolute file path.
sub state_path
{
    my ( $self, $key ) = @_;
    my $safe = $key;
    $safe =~ s/[^A-Za-z0-9_.-]/_/g;
    return File::Spec->catfile( $self->{dir}, "item-$safe.json" );
}

# Usage     : $state->save_item($key, \%data)
# Purpose   : Persists an open item's state (round, tries, request_turns, last_reviewed, agents_base).
# Returns   : 1 on success, 0 on write failure.
sub save_item
{
    my ( $self, $key, $data ) = @_;
    my $path = $self->state_path($key);
    open( my $fh, '>:raw', $path ) or return 0;
    print {$fh} JSON::PP->new->utf8->canonical->pretty->encode($data);
    close($fh);
    return 1;
}

# Usage     : my $data = $state->load_item($key)
# Purpose   : Loads an open item's saved state if present.
# Returns   : Hashref, or undef when no state file exists or it is unreadable.
sub load_item
{
    my ( $self, $key ) = @_;
    my $path = $self->state_path($key);
    return if !-f $path;
    open( my $fh, '<:raw', $path ) or return;
    my $raw = do { local $/; <$fh> };
    close($fh);
    my $data = eval { JSON::PP::decode_json($raw) };
    return ref $data eq 'HASH' ? $data : undef;
}

# Usage     : $state->remove_item($key)
# Purpose   : Removes an item's state file once landed or closed.
# Returns   : 1.
sub remove_item
{
    my ( $self, $key ) = @_;
    my $path = $self->state_path($key);
    unlink($path) if -f $path;
    return 1;
}

# Usage     : my $path = $state->save_turn_output($item_key, $round, $role, $try, $text)
# Purpose   : Saves the raw output of one turn without overwriting earlier logs on resume
#             or re-entered rounds (F49).
# Returns   : Path to the saved file.
sub save_turn_output
{
    my ( $self, $key, $round, $role, $try, $text ) = @_;
    my $safe = $key;
    $safe =~ s/[^A-Za-z0-9_.-]/_/g;
    my $path = File::Spec->catfile( $self->{turns_dir}, "$safe-r$round-$role-t$try.log" );
    if ( -e $path ) {
        my $n = 2;
        while ( -e ( my $cand = File::Spec->catfile( $self->{turns_dir}, "$safe-r$round-$role-t$try-$n.log" ) ) ) {
            $n++;
        }
        $path = File::Spec->catfile( $self->{turns_dir}, "$safe-r$round-$role-t$try-$n.log" );
    }
    if ( open( my $fh, '>:utf8', $path ) ) {
        print {$fh} ( $text // '' );
        close($fh);
    }
    else {
        warn "aapp-loop: warning: cannot write turn log '$path': $!\n";
    }
    return $path;
}

# Usage     : $state->record_summary(\%entry)
# Purpose   : Adds one finished item's summary entry for the end-of-run table.
# Returns   : 1.
sub record_summary
{
    my ( $self, $entry ) = @_;
    push @{ $self->{items} }, $entry;
    return 1;
}

# Usage     : my $text = $state->format_summary(%opt)
# Purpose   : Formats the end-of-run summary table with outcomes, rounds, tries, notes and next step.
# Returns   : Multi-line string.
sub format_summary
{
    my ( $self, %opt ) = @_;
    my @out;
    push @out, "=== aapp-loop summary ===";
    push @out, "config: $opt{config_path}" . ( $opt{explicit_config} ? ' (explicit)' : '' ) if defined $opt{config_path};
    push @out, "items: " . scalar( @{ $self->{items} } );

    for my $it ( @{ $self->{items} } ) {
        my $line = sprintf(
            "  %-12s  %-14s  rounds=%d  tries=%d",
            $it->{id}      // '?',
            $it->{outcome} // '?',
            $it->{rounds}  // 0,
            $it->{tries}   // 0,
        );
        $line .= "  tasks=$it->{tasks}" if defined $it->{tasks} && $it->{tasks} ne '';
        $line .= "  models=" . join( ',', @{ $it->{models} } ) if ref $it->{models} eq 'ARRAY' && @{ $it->{models} };
        push @out, $line;

        push @out, "    reason: $it->{reason}"           if defined $it->{reason} && $it->{reason} ne '';
        push @out, "    next: $it->{next}"               if defined $it->{next} && $it->{next} ne '';
        push @out, "    output: $it->{raw_output}"       if defined $it->{raw_output} && $it->{raw_output} ne '';
        push @out, "    design notes: " . scalar( @{ $it->{design_notes} } )
            if ref $it->{design_notes} eq 'ARRAY' && @{ $it->{design_notes} };
        for my $dn ( @{ $it->{design_notes} // [] } ) {
            push @out, "      - $dn";
        }
        if ( ref $it->{agents_commits} eq 'ARRAY' && @{ $it->{agents_commits} } ) {
            push @out, "    .agents commits: " . join( ', ', @{ $it->{agents_commits} } );
        }
        if ( ref $it->{other_agents_dirty} eq 'ARRAY' && @{ $it->{other_agents_dirty} } ) {
            push @out, "    .agents uncommitted (untouched): " . join( ', ', @{ $it->{other_agents_dirty} } );
        }
        if ( $it->{has_notes} ) {
            push @out, "    notes: present (withheld from prompt unless send_notes = true)";
        }
        if ( ref $it->{issues_logged} eq 'ARRAY' && @{ $it->{issues_logged} } ) {
            push @out, "    issues logged: " . join( ', ', @{ $it->{issues_logged} } );
        }
    }

    return join( "\n", @out ) . "\n";
}

1;
