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

    my $printers = ref $report->{printers} eq 'ARRAY' ? $report->{printers} : [];
    foreach my $name ( grep { defined && !ref && length } @$printers ) {
        $pc->{printers}{$name} ||= { first_seen => $now };
        $pc->{printers}{$name}{last_seen} = $now;
    }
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

    my $category = $failure->{category} || 'connection';
    my $entry    = $pc->{failures}{$category} ||= { count => 0, first_seen => $now };
    $entry->{count}++;
    $entry->{last_seen} = $now;
    $entry->{$_} = $failure->{$_}
        for qw(failure_type error_message error_name timeout_ms printer user_agent page_url);

    return $key;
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

# Find (or create) the record a report belongs to
sub _pc_for {
    my ( $records, $overrides, $report ) = @_;

    my $branch      = $report->{branch}      || 'unknown';
    my $register_id = $report->{register_id} || 'none';
    my $pcs         = $records->{$branch}{$register_id} ||= {};

    my $id       = clean_pc_id( $report->{pc_id} );
    my $hostname = clean_hostname( $report->{hostname} );

    my $key = $hostname;
    if ( !$key && $id ) {
        ($key) = grep { $pcs->{$_}{pc_ids}{$id} } sort keys %$pcs;
        $key ||= "browser-$id";
    }
    $key ||= 'unidentified';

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
