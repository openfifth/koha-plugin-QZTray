package Koha::Plugin::Com::OpenFifth::QZTray::Tills;

# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Per-PC till records: what each PC on each register last reported, and what
# that says about it. Plain data in, plain data out: no database, no Koha.
#
# $records  = { branch => { register_id => { pc_key => \%pc } } }
# $overrides = { pc_key => { register_id => printer } }
#
# A pc_key is the PC's hostname when known, otherwise "browser-<id>",
# otherwise "unidentified".

use Modern::Perl;

use constant PRUNE_AFTER      => 30 * 86_400;
use constant DRAWER_ERROR_FOR => 7 * 86_400;

# Unchanged news is only written again after this long
use constant REPEAT_AFTER => 15 * 60;

# Bounds on what a till can make us keep
use constant MAX_PRINTERS => 100;
use constant MAX_NAME     => 255;
use constant MAX_TEXT     => 500;

my %CATEGORY = map { $_ => 1 } qw(connection drawer hostname);

sub clean_pc_id {
    my ($id) = @_;
    return defined $id && $id =~ /\A([a-z0-9]{8,32})\z/ ? $1 : '';
}

sub clean_hostname {
    my ($hostname) = @_;
    return '' unless defined $hostname;
    $hostname = lc $hostname;
    $hostname =~ s/[^a-z0-9._-]//g;
    return substr( $hostname, 0, 255 );
}

sub clean_version {
    my ($version) = @_;
    return '' unless defined $version && length($version) <= 32;
    return $version =~ /\A(\d+(?:\.\d+){1,3}(?:[-+][0-9A-Za-z.]+)?)\z/ ? $1 : '';
}

# QZ Tray before 2.2.2 cannot report a hostname (see qz-drawer.js)
sub needs_update {
    my ($version) = @_;
    my ( $major, $minor, $patch ) = ( $version // '' ) =~ /\A(\d+)\.(\d+)(?:\.(\d+))?/;
    return 0 unless defined $major;
    return ( $major <=> 2 || $minor <=> 2 || ( $patch // 0 ) <=> 2 ) < 0 ? 1 : 0;
}

sub record_report {
    my ( $records, $overrides, $report ) = @_;

    my ( $key, $pc ) = _pc_for( $records, $overrides, $report );
    my $now = $report->{now};

    my $version = clean_version( $report->{qz_version} );
    $pc->{qz_version} = $version if $version;

    foreach my $name ( _printer_names( $report->{printers} ) ) {
        $pc->{printers}{$name} ||= { first_seen => $now };
        $pc->{printers}{$name}{last_seen} = $now;
    }
    # Keep the most recently seen if a PC has reported implausibly many
    my @names = sort { $pc->{printers}{$b}{last_seen} <=> $pc->{printers}{$a}{last_seen} } keys %{ $pc->{printers} || {} };
    delete @{ $pc->{printers} }{ splice @names, MAX_PRINTERS } if @names > MAX_PRINTERS;

    $pc->{last_printers_report} = $now;
    $pc->{last_connected}       = $now;

    return $key;
}

sub record_failure {
    my ( $records, $overrides, $failure ) = @_;

    my ( $key, $pc ) = _pc_for( $records, $overrides, $failure );
    my $now = $failure->{now};

    my $version = clean_version( $failure->{qz_version} );
    $pc->{qz_version} = $version if $version;

    my $category = _category($failure);
    my $entry    = $pc->{failures}{$category} ||= { count => 0, first_seen => $now };
    $entry->{count}++;
    $entry->{last_seen} = $now;
    $entry->{$_} = _text( $failure->{$_} )
        for qw(failure_type error_message error_name timeout_ms printer user_agent page_url);

    return $key;
}

# The key a PC's record and saved printer live under
sub key_for {
    my ( $records, $branch, $register_id, $hostname, $pc_id ) = @_;

    my $key = clean_hostname($hostname);
    return $key if $key;

    my $id = clean_pc_id($pc_id) or return 'unidentified';
    my $pcs = $records->{ $branch || 'unknown' }{ $register_id || 'none' } || {};
    ($key) = grep { $pcs->{$_}{pc_ids}{$id} } sort keys %$pcs;

    return $key || "browser-$id";
}

sub _category {
    my ($failure) = @_;
    my $category = $failure->{category} || 'connection';
    return $CATEGORY{$category} ? $category : 'other';
}

sub _text {
    my ($value) = @_;
    return defined $value ? substr( $value, 0, MAX_TEXT ) : undef;
}

sub _printer_names {
    my ($printers) = @_;
    return () unless ref $printers eq 'ARRAY';
    my @names = map { substr( $_, 0, MAX_NAME ) } grep { defined && !ref && length } @$printers;
    splice @names, MAX_PRINTERS if @names > MAX_PRINTERS;
    return @names;
}

# True when a report or failure says nothing that was not recorded recently, so
# that it need not be written. $kind is 'report' or 'failure'.
sub nothing_new {
    my ( $records, $kind, $entry ) = @_;

    my $branch      = $entry->{branch}      || 'unknown';
    my $register_id = $entry->{register_id} || 'none';
    my $pcs         = ( $records->{$branch} || {} )->{$register_id} or return 0;
    my $key         = key_for( $records, $branch, $register_id, $entry->{hostname}, $entry->{pc_id} );
    my $pc          = $pcs->{$key} or return 0;

    my $id = clean_pc_id( $entry->{pc_id} );
    return 0 if $id && !$pc->{pc_ids}{$id};
    return 0 if $id && $key ne "browser-$id" && $pcs->{"browser-$id"};

    my $version = clean_version( $entry->{qz_version} );
    return 0 if $version && $version ne ( $pc->{qz_version} // '' );

    my $now        = $entry->{now};
    my $connected  = $pc->{last_connected} // 0;
    my $connection = ( $pc->{failures} || {} )->{connection};

    if ( $kind eq 'failure' ) {
        return
               _category($entry) eq 'connection'
            && $connection
            && $connection->{last_seen} > $connected
            && $now - $connection->{last_seen} < REPEAT_AFTER
            && ( $connection->{error_message} // '' ) eq ( _text( $entry->{error_message} ) // '' ) ? 1 : 0;
    }

    return 0 unless $connected && $now - $connected < REPEAT_AFTER;
    return 0 if $connection && $connection->{last_seen} > $connected;

    my %last = map { $_ => 1 }
        grep { $pc->{printers}{$_}{last_seen} == $pc->{last_printers_report} } keys %{ $pc->{printers} || {} };
    my %this = map { $_ => 1 } _printer_names( $entry->{printers} );
    return join( "\0", sort keys %last ) eq join( "\0", sort keys %this ) ? 1 : 0;
}

sub prune {
    my ( $records, $now ) = @_;

    foreach my $branch ( keys %$records ) {
        foreach my $register_id ( keys %{ $records->{$branch} } ) {
            my $pcs = $records->{$branch}{$register_id};
            delete @{$pcs}{ grep { $now - ( $pcs->{$_}{last_seen} // 0 ) > PRUNE_AFTER } keys %$pcs };
            delete $records->{$branch}{$register_id} unless %$pcs;
        }
        delete $records->{$branch} unless %{ $records->{$branch} };
    }
    return;
}

sub status {
    my ( $pc, $now ) = @_;

    return 'not_seen' unless $pc && $pc->{last_seen};

    my $failures   = $pc->{failures} || {};
    my $connection = $failures->{connection};
    return 'cannot_connect'
        if $connection && $connection->{last_seen} > ( $pc->{last_connected} // 0 );

    return 'update_qz' if needs_update( $pc->{qz_version} );

    my $drawer = $failures->{drawer};
    return 'drawer_error' if $drawer && $now - $drawer->{last_seen} <= DRAWER_ERROR_FOR;

    return 'connected';
}

my %PROBLEM = map { $_ => 1 } qw(cannot_connect update_qz drawer_error);

# Everything the Tills tab shows, grouped branch -> register -> PC
sub build_view {
    my (%args) = @_;
    my ( $records, $overrides, $mappings, $now ) = @args{qw(records overrides mappings now)};

    my %branches;
    my %registers;
    foreach my $register ( @{ $args{registers} } ) {
        my $branch = $register->{branch_code};
        $branches{$branch} ||= { code => $branch, name => $register->{branch_name} || $branch };
        $registers{$branch}{ $register->{id} } = $register->{name};
    }

    # Reports sent with no register selected
    foreach my $branch ( keys %$records ) {
        next unless $records->{$branch}{none};
        $branches{$branch} ||= { code => $branch, name => $branch };
        $registers{$branch}{none} = 'No register selected';
    }

    my @view;
    foreach my $branch ( sort { lc $a->{name} cmp lc $b->{name} } values %branches ) {
        my $code = $branch->{code};
        my $of   = $registers{$code};
        my @rows;

        foreach my $register_id ( sort { lc $of->{$a} cmp lc $of->{$b} } keys %$of ) {
            my $pcs = $records->{$code}{$register_id} || {};

            my %keys = map { $_ => 1 }
                grep { $now - ( $pcs->{$_}{last_seen} // 0 ) <= PRUNE_AFTER } keys %$pcs;

            # A saved choice stays visible even if that PC has gone quiet
            $keys{$_} = 1
                for grep { defined $overrides->{$_}{$register_id} } keys %$overrides;

            my @pcs = map {
                _pc_view( $_, $pcs->{$_}, $overrides->{$_}{$register_id}, $args{is_supported}, $now )
            } keys %keys;
            @pcs = sort { lc $a->{label} cmp lc $b->{label} || $a->{key} cmp $b->{key} } @pcs;

            my %found   = map { $_->{name} => 1 } map { grep { !$_->{missing} } @{ $_->{options} } } @pcs;
            my $default = $mappings->{$register_id} // '';

            push @rows, {
                id              => $register_id,
                name            => $of->{$register_id},
                default         => $default,
                default_options => _options( [ keys %found ], $default ),
                pcs             => \@pcs,
            };
        }

        push @view, { %$branch, registers => \@rows };
    }

    return \@view;
}

sub _pc_view {
    my ( $key, $pc, $saved, $is_supported, $now ) = @_;

    my $seen = $pc && $pc->{last_seen} && $now - $pc->{last_seen} <= PRUNE_AFTER ? $pc : undef;
    my @pc_ids = sort keys %{ $seen ? $seen->{pc_ids} || {} : {} };
    push @pc_ids, $1 if !@pc_ids && $key =~ /\Abrowser-(.+)\z/;

    my $printers = $seen ? $seen->{printers} || {} : {};
    my ( @supported, @unsupported, @current );
    foreach my $name ( sort keys %$printers ) {
        my $entry = { name => $name, last_seen => $printers->{$name}{last_seen} };
        if ( $is_supported->($name) ) {
            push @supported, $entry;
            push @current, $name
                if $printers->{$name}{last_seen} == ( $seen->{last_printers_report} // 0 );
        }
        else {
            push @unsupported, $entry;
        }
    }

    my $hostname = $key =~ /\Abrowser-/ || $key eq 'unidentified' ? '' : $key;
    my $label
        = $hostname              ? $hostname
        : $key eq 'unidentified' ? 'Unidentified PC'
        :                          'Unnamed (' . substr( $pc_ids[0] // '????', 0, 4 ) . ')';

    my $status   = status( $seen, $now );
    my $failures = $seen ? $seen->{failures} || {} : {};

    return {
        key         => $key,
        label       => $label,
        hostname    => $hostname,
        pc_ids      => \@pc_ids,
        status      => $status,
        problem     => $PROBLEM{$status} || ( @unsupported && !@supported ) ? 1 : 0,
        qz_version  => $seen ? $seen->{qz_version} // '' : '',
        saved       => $saved // '',
        options     => _options( \@current, $saved // '' ),
        supported   => \@supported,
        unsupported => \@unsupported,
        failures    => [ map { +{ %{ $failures->{$_} }, category => $_ } } sort keys %$failures ],
        last_seen   => $seen ? $seen->{last_seen} : undef,
    };
}

# Dropdown entries: what is there now, plus a saved value that no longer is
sub _options {
    my ( $names, $saved ) = @_;

    my @options = map { +{ name => $_, missing => 0 } } sort @$names;
    push @options, { name => $saved, missing => 1 }
        if length $saved && !grep { $_ eq $saved } @$names;

    return \@options;
}

# Apply the dropdowns an admin actually changed. Each field "x" comes with
# "orig|x", the value the page was drawn with, so that a choice a till saved
# while the page was open is left alone. Returns the number applied.
sub apply_changes {
    my ( $params, $mappings, $overrides ) = @_;
    my $changed = 0;

    foreach my $name ( sort keys %$params ) {
        my ( $register_id, $key );
        if ( $name =~ /\Adefault\|(\d+)\z/ ) {
            $register_id = $1;
        }
        elsif ( $name =~ /\Apc\|(\d+)\|([a-z0-9._-]+)\z/ && $2 ne 'unidentified' ) {
            ( $register_id, $key ) = ( $1, $2 );
        }
        else {
            next;
        }

        my $value = $params->{$name} // '';
        next if $value eq ( $params->{"orig|$name"} // '' );
        $value =~ s/[<>&"'\x00-\x1F\x7F]//g;
        $changed++;

        if ( !defined $key ) {
            length $value ? ( $mappings->{$register_id} = $value ) : delete $mappings->{$register_id};
        }
        elsif ( length $value ) {
            $overrides->{$key}{$register_id} = $value;
        }
        elsif ( $overrides->{$key} ) {
            delete $overrides->{$key}{$register_id};
            delete $overrides->{$key} unless %{ $overrides->{$key} };
        }
    }

    return $changed;
}

# Find (or create) the record a report belongs to
sub _pc_for {
    my ( $records, $overrides, $report ) = @_;

    my $branch      = $report->{branch}      || 'unknown';
    my $register_id = $report->{register_id} || 'none';
    my $pcs         = $records->{$branch}{$register_id} ||= {};

    my $id       = clean_pc_id( $report->{pc_id} );
    my $hostname = clean_hostname( $report->{hostname} );

    my $key = key_for( $records, $branch, $register_id, $hostname, $id );

    my $pc = $pcs->{$key} ||= {};
    $pc->{hostname} = $hostname if $hostname;

    if ($id) {
        $pc->{pc_ids}{$id} = 1;
        _merge_unnamed( $pcs, $overrides, "browser-$id", $key, $register_id ) if $hostname;
    }

    $pc->{last_seen} = $report->{now};

    return ( $key, $pc );
}

# A PC that was unnamed has now told us its hostname: fold the old record, and
# the printer chosen for it, into the hostname one.
sub _merge_unnamed {
    my ( $pcs, $overrides, $unnamed, $key, $register_id ) = @_;

    my $old = delete $pcs->{$unnamed};
    if ($old) {
        my $pc = $pcs->{$key};
        $pc->{qz_version} //= $old->{qz_version};
        $pc->{$_} //= $old->{$_} for qw(last_connected last_printers_report);
        $pc->{pc_ids} = { %{ $old->{pc_ids} || {} }, %{ $pc->{pc_ids} || {} } };

        foreach my $name ( keys %{ $old->{printers} || {} } ) {
            my $was = $old->{printers}{$name};
            my $is  = $pc->{printers}{$name} ||= {%$was};
            $is->{first_seen} = $was->{first_seen} if $was->{first_seen} < $is->{first_seen};
        }
        $pc->{failures}{$_} ||= $old->{failures}{$_} for keys %{ $old->{failures} || {} };
    }

    my $choice = $overrides->{$unnamed} && delete $overrides->{$unnamed}{$register_id};
    $overrides->{$key}{$register_id} //= $choice if defined $choice;
    delete $overrides->{$unnamed} if $overrides->{$unnamed} && !%{ $overrides->{$unnamed} };
    return;
}

1;
