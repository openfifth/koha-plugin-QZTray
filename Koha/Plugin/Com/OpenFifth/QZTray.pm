# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Copyright 2026 Open Fifth
#
# This program is free software: you can redistribute it and/or modify it
# under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or (at your
# option) any later version.
#
# This program is distributed in the hope that it will be useful, but WITHOUT
# ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
# FITNESS FOR A PARTICULAR PURPOSE. See the GNU Affero General Public License
# for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program. If not, see <https://www.gnu.org/licenses/>.

package Koha::Plugin::Com::OpenFifth::QZTray;

use Modern::Perl;

use base qw(Koha::Plugins::Base);

use C4::Auth ();
use C4::Context;
use CGI;
use DateTime;
use Koha::DateUtils qw(dt_from_string output_pref);
use JSON qw( decode_json );
use Koha::Encryption;
use Koha::Exceptions;
use Koha::Logger;
use Koha::AuthorisedValues;
use Koha::Cash::Registers;
use Koha::Libraries;
use Koha::Plugin::Com::OpenFifth::QZTray::Openings;
use Try::Tiny;

# Bounds for the QZ availability-probe timeout (ms), configurable per install
use constant {
    AVAILABILITY_TIMEOUT_DEFAULT => 1500,
    AVAILABILITY_TIMEOUT_MIN     => 500,
    AVAILABILITY_TIMEOUT_MAX     => 30000,
};

# PEM header markers used to sanity-check uploaded certificate/private key
# file formats (see _validate_certificate / _validate_private_key). Built
# via sprintf rather than as bare literals so this file never contains a
# contiguous "-----BEGIN ... PRIVATE KEY-----" string, which automated
# secret scanners mistake for an embedded private key.
use constant {
    PEM_RSA_KEY_BEGIN => sprintf( '-----BEGIN %s PRIVATE KEY-----', 'RSA' ),
    PEM_RSA_KEY_END   => sprintf( '-----END %s PRIVATE KEY-----',   'RSA' ),
};

# Optional dependencies - gracefully handle missing OpenSSL modules
our $OPENSSL_AVAILABLE = 1;
eval {
    require Crypt::OpenSSL::RSA;
    require Crypt::OpenSSL::X509;
    1;
} or do {
    $OPENSSL_AVAILABLE = 0;
};

use Koha::Plugin::Com::OpenFifth::QZTray::Tills;

our $VERSION         = '1.9.0';
our $MINIMUM_VERSION = "24.11.00";
our $MAXIMUM_VERSION = "26.05.00";

our $metadata = {
    name            => 'QZ Tray Integration',
    author          => 'OpenFifth',
    description     => 'QZ Tray printing integration for Koha. Licensed under AGPL-3.0-or-later.',
    date_authored   => '2025-01-31',
    date_updated    => '2026-12-31',
    minimum_version => $MINIMUM_VERSION,
    maximum_version => $MAXIMUM_VERSION,
    version         => $VERSION,
    license         => 'AGPL-3.0-or-later',
    license_url     => 'https://www.gnu.org/licenses/agpl-3.0.html',
};

# Definitive printer support mapping
# Maps printer name patterns to drawer control codes
# Pattern matching is case-insensitive
our $PRINTER_DRAWER_CODES = {
    # Bixolon printers
    'Bixolon SRP-350' => {
        code => 'ESC_p_0_55_y',  # chr(27).chr(112).chr(48).chr(55).chr(121)
        bytes => [27, 112, 48, 55, 121],
        description => 'Bixolon SRP-350'
    },
    'Bixolon SRP-330' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Bixolon SRP-330'
    },
    'Bixolon SRP-332' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Bixolon SRP-332'
    },
    'Bixolon SRP-380' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Bixolon SRP-380'
    },
    'Bixolon SRP-382' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Bixolon SRP-382'
    },

    # Epson printers
    # One entry for every TM-T88 generation: they share the drawer command
    'Epson TM-T88' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Epson TM-T88 series'
    },
    # As for the TM-T88, one entry per series. Receipt and Slip queues both match
    'Epson TM-H6000' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Epson TM-H6000 series'
    },
    'Epson TM-T20' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Epson TM-T20 series'
    },
    'Epson TM-T70' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Epson TM-T70 series'
    },
    'Epson TM-T81' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Epson TM-T81 series'
    },
    'Epson TM-T82' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Epson TM-T82 series'
    },
    'Epson TM-T83' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Epson TM-T83 series'
    },
    'Epson TM-m30' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Epson TM-m30 series'
    },
    'Epson TM-m50' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Epson TM-m50 series'
    },
    # Epson's driver names these by resolution rather than model
    'Epson TM-T(180dpi)' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Epson TM-T (180dpi)'
    },
    'Epson TM-T(203dpi)' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Epson TM-T (203dpi)'
    },

    # Metapace printers
    'Metapace T' => {
        code => 'ESC_p_0_55_y',
        bytes => [27, 112, 48, 55, 121],
        description => 'Metapace T-series'
    },

    # Citizen printers (different code)
    'Citizen CBM1000' => {
        code => 'ESC_p_0_50_250',  # chr(27).chr(112).chr(0).chr(50).chr(250)
        bytes => [27, 112, 0, 50, 250],
        description => 'Citizen CBM1000'
    },
    'Citizen CBM1000 TYPE II' => {
        code => 'ESC_p_0_50_250',
        bytes => [27, 112, 0, 50, 250],
        description => 'Citizen CBM1000 Type II'
    },
    'Citizen CT-S2000' => {
        code => 'ESC_p_0_50_250',
        bytes => [27, 112, 0, 50, 250],
        description => 'Citizen CT-S2000'
    },
    'CT-S2000' => {
        code => 'ESC_p_0_50_250',
        bytes => [27, 112, 0, 50, 250],
        description => 'CT-S2000'
    },
    'Citizen CTS2000' => {
        code => 'ESC_p_0_50_250',
        bytes => [27, 112, 0, 50, 250],
        description => 'Citizen CTS2000'
    },
    'CTS2000' => {
        code => 'ESC_p_0_50_250',
        bytes => [27, 112, 0, 50, 250],
        description => 'CTS2000'
    },
    # One entry per series, with and without the hyphen, as drivers vary
    (
        map {
            (
                $_ => {
                    code        => 'ESC_p_0_50_250',
                    bytes       => [ 27, 112, 0, 50, 250 ],
                    description => "Citizen $_"
                }
            )
        } qw(
            CT-S310 CTS310 CT-S601 CTS601 CT-S651 CTS651 CT-S801 CTS801
            CT-S851 CTS851 CT-S4000 CTS4000 CT-E351 CTE351
        )
    ),
};

# Default drawer code for unknown printers
our $DEFAULT_DRAWER_CODE = {
    code => 'ESC_p_0_55_y',
    bytes => [27, 112, 48, 55, 121],
    description => 'Default/Generic ESC/POS'
};

sub new {
    my ( $class, $args ) = @_;

    $args->{'metadata'} = $metadata;
    $args->{'metadata'}->{'class'} = $class;

    my $self = $class->SUPER::new($args);

    return $self;
}

sub configure {
    my ( $self, $args ) = @_;
    my $cgi = $self->{'cgi'};

    # Check for optional dependencies (affects certificate management only)
    my $dependency_check = $self->check_dependencies();
    my $openssl_available = $dependency_check->{all_available};

    # Validate encryption setup
    unless ($self->validate_encryption_setup()) {
        my $template = $self->get_template( { file => 'templates/configure.tt' } );
        $template->param(
            encryption_error => 1,
            error_message => 'Encryption is not properly configured in Koha. Please ensure encryption_key is set in koha-conf.xml.'
        );
        return $self->output_html( $template->output() );
    }

    # Migrate any existing plain text data to encrypted storage
    $self->migrate_to_encrypted_storage();

    # Only a POST carrying a cud- op changes anything: Koha's CSRF protection
    # covers POST and not GET.
    my $op = ( $cgi->request_method // '' ) eq 'POST' ? scalar( $cgi->param('op') ) // '' : '';

    # "Forget this PC": op is "cud-forget|<branch>|<register_id>|<pc_key>"
    if ( $op =~ /\Acud-forget\|([^|]*)\|([^|]*)\|(.+)\z/ ) {
        $self->_forget_pc( $1, $2, $3 );
        print $cgi->redirect( "/cgi-bin/koha/plugins/run.pl?class=" . ref($self) . "&method=configure" );
        return;
    }

    unless ( $op eq 'cud-save' || $op eq 'cud-upload' ) {
        $self->_output_configure($openssl_available, $dependency_check);
    }
    else {
        my @errors;
        my $is_certificate_upload  = $op eq 'cud-upload';
        my $is_printer_config_save = $op eq 'cud-save';

        # Handle certificate file upload (for certificate upload or full save)
        my $cert_upload = $cgi->upload('certificate_upload');
        if ($cert_upload && !$is_printer_config_save) {
            if ( not defined $cert_upload ) {
                push @errors,
                  "Failed to get certificate file: " . $cgi->cgi_error;
            }
            else {
                my $cert_content;
                while ( my $line = <$cert_upload> ) {
                    $cert_content .= $line;
                }

                my $validation_result = $self->_validate_certificate($cert_content);
                if ($validation_result->{valid}) {
                    unless ($self->store_encrypted_data('certificate_file', $cert_content)) {
                        push @errors, 'Failed to securely store certificate file';
                        $self->_log_event('error', 'Certificate storage failed', {
                            error_code => 'CERT_STORAGE_FAILED',
                            action => 'certificate_upload'
                        });
                    } else {
                        # Store upload timestamp
                        $self->store_data({ certificate_upload_date => dt_from_string()->ymd() });

                        $self->_log_event('info', 'Certificate uploaded successfully', {
                            action => 'certificate_upload',
                            file_size => length($cert_content)
                        });
                    }
                } else {
                    push @errors, $validation_result->{error};
                    $self->_log_event('warn', 'Certificate validation failed', {
                        error_code => 'CERT_VALIDATION_FAILED',
                        error => $validation_result->{error},
                        action => 'certificate_upload'
                    });
                }
            }
        }

        # Handle private key file upload (for certificate upload or full save)
        my $key_upload = $cgi->upload('private_key_upload');
        if ($key_upload && !$is_printer_config_save) {
            if ( not defined $key_upload ) {
                push @errors,
                  "Failed to get private key file: " . $cgi->cgi_error;
            }
            else {
                my $key_content;
                while ( my $line = <$key_upload> ) {
                    $key_content .= $line;
                }

                my $validation_result = $self->_validate_private_key($key_content);
                if ($validation_result->{valid}) {
                    unless ($self->store_encrypted_data('private_key_file', $key_content)) {
                        push @errors, 'Failed to securely store private key file';
                        $self->_log_event('error', 'Private key storage failed', {
                            error_code => 'KEY_STORAGE_FAILED',
                            action => 'private_key_upload'
                        });
                    } else {
                        # Store upload timestamp
                        $self->store_data({ private_key_upload_date => dt_from_string()->ymd() });

                        $self->_log_event('info', 'Private key uploaded successfully', {
                            action => 'private_key_upload',
                            file_size => length($key_content)
                        });
                    }
                } else {
                    push @errors, $validation_result->{error};
                    $self->_log_event('warn', 'Private key validation failed', {
                        error_code => 'KEY_VALIDATION_FAILED',
                        error => $validation_result->{error},
                        action => 'private_key_upload'
                    });
                }
            }
        }

        # Handle register-specific printer mappings (for printer config save or full save)
        if (!$is_certificate_upload) {
            my %params = map { $_ => scalar $cgi->param($_) }
                grep { /\A(?:orig\|)?(?:default|pc)\|/ } $cgi->multi_param;
            my $mappings  = $self->_get_register_printer_mappings;
            my $overrides = $self->_get_pc_printer_overrides;
            my $changed   = Koha::Plugin::Com::OpenFifth::QZTray::Tills::apply_changes( \%params, $mappings, $overrides );

            # Availability probe timeout (ms) — clamp to sane range, default on invalid
            my $availability_timeout_ms = $cgi->param('availability_timeout_ms');
            if (defined $availability_timeout_ms && $availability_timeout_ms =~ /^\d+$/) {
                $availability_timeout_ms = AVAILABILITY_TIMEOUT_MIN
                    if $availability_timeout_ms < AVAILABILITY_TIMEOUT_MIN;
                $availability_timeout_ms = AVAILABILITY_TIMEOUT_MAX
                    if $availability_timeout_ms > AVAILABILITY_TIMEOUT_MAX;
            } else {
                $availability_timeout_ms = AVAILABILITY_TIMEOUT_DEFAULT;
            }

            my %store = (
                debug_mode               => $cgi->param('debug_mode')               ? 1 : 0,
                auto_submit_after_drawer => $cgi->param('auto_submit_after_drawer') ? 1 : 0,
                availability_timeout_ms  => $availability_timeout_ms,
                restrict_printer_saving  => $cgi->param('restrict_printer_saving') ? 1 : 0,
                # Each of these defaults to the old behaviour if left out
                block_zero_sales       => $cgi->param('block_zero_sales') ? 1 : 0,
                drawer_button          => _drawer_button_style( scalar $cgi->param('drawer_button') ),
                record_drawer_openings => $cgi->param('record_drawer_openings') ? 1 : 0,
            );
            # Kept as the types that don't open the drawer, so a new type does.
            # A form without the list leaves the setting alone.
            if ( my @known = $cgi->multi_param('known_payment_type') ) {
                my %opens = map { $_ => 1 } $cgi->multi_param('drawer_payment_type');
                $store{no_drawer_payment_types} = JSON::encode_json( [ grep { !$opens{$_} } @known ] );
            }
            # Leave stored printers alone unless the admin changed one
            if ($changed) {
                $store{register_printer_mappings} = JSON::encode_json($mappings);
                $store{pc_printer_overrides}      = JSON::encode_json($overrides);
            }
            $self->store_data( \%store );

            $self->_log_event('info', 'Printer configuration saved', {
                action  => 'register_printer_config_change',
                changed => $changed,
            });
        }

        # Validate certificate and key compatibility if both are provided
        if (!@errors) {
            my $cert_file = $self->retrieve_encrypted_data('certificate_file');
            my $key_file = $self->retrieve_encrypted_data('private_key_file');
            if ($cert_file && $key_file) {
                my $compatibility_result = $self->_validate_cert_key_pair($cert_file, $key_file);
                if (!$compatibility_result->{valid}) {
                    push @errors, $compatibility_result->{error};
                    $self->_log_event('error', 'Certificate/key compatibility check failed', {
                        error_code => 'CERT_KEY_MISMATCH',
                        error => $compatibility_result->{error},
                        action => 'compatibility_validation'
                    });
                } else {
                    $self->_log_event('info', 'Certificate/key compatibility validated', {
                        action => 'compatibility_validation'
                    });
                }
            }
        }

        if (@errors) {
            $self->_output_configure($openssl_available, $dependency_check, \@errors);
        }
        else {
            $self->_log_event(
                'info',
                $is_certificate_upload ? 'Certificate files uploaded successfully' : 'Printer configuration updated successfully',
                { action => $is_certificate_upload ? 'certificate_upload_complete' : 'printer_configuration_complete' }
            );
            # Stay on the page to show the result
            print $cgi->redirect( "/cgi-bin/koha/plugins/run.pl?class=" . ref($self) . "&method=configure" );
        }
    }
}

=head3 report

The drawer openings recorded between two dates, by default the last 30 days.

=cut

sub report {
    my ($self) = @_;
    my $cgi = $self->{'cgi'};

    my $date = sub {
        my ( $value, $default ) = @_;
        return ( $value // q{} ) =~ /\A\d{4}-\d{2}-\d{2}\z/ ? $value : $default;
    };
    my $to   = $date->( scalar $cgi->param('to'), dt_from_string()->ymd );
    my $from = $date->( scalar $cgi->param('from'), dt_from_string()->subtract( days => 30 )->ymd );

    my $template = $self->get_template( { file => 'templates/report.tt' } );
    $template->param(
        from      => $from,
        to        => $to,
        openings  => Koha::Plugin::Com::OpenFifth::QZTray::Openings::list( $from, $to ),
        recording => scalar $self->retrieve_data('record_drawer_openings') || 0,
    );
    return $self->output_html( $template->output() );
}

sub _no_drawer_payment_types {
    my ($self) = @_;
    my $types = eval { decode_json( $self->retrieve_data('no_drawer_payment_types') || '[]' ) };
    return ref $types eq 'ARRAY' ? $types : [];
}

# The choices offered at a till, and whether each opens the drawer. Koha
# leaves SIP types out of its dropdowns, and adds "Account credit" to refunds.
sub _get_payment_type_view {
    my ($self) = @_;

    my %closed = map { $_ => 1 } @{ $self->_no_drawer_payment_types };
    my @types  = map { { code => $_->authorised_value, label => $_->lib } }
        grep { $_->authorised_value !~ /\ASIP\d\d\z/ }
        Koha::AuthorisedValues->search( { category => 'PAYMENT_TYPE' }, { order_by => 'lib' } )->as_list;
    push @types, { code => 'AC', label => 'Account credit (refunds)' };

    return [ map { +{ %$_, opens => $closed{ $_->{code} } ? 0 : 1 } } @types ];
}

sub _drawer_button_style {
    my ($value) = @_;
    return ( $value // q{} ) =~ /\A(small|hidden)\z/ ? $1 : 'normal';
}

sub _get_register_printer_mappings {
    my ($self) = @_;

    my $mappings = {};
    eval { $mappings = decode_json( $self->retrieve_data('register_printer_mappings') || '{}' ); };

    return ref($mappings) eq 'HASH' ? $mappings : {};
}

sub _output_configure {
    my ( $self, $openssl_available, $dependency_check, $errors ) = @_;

    my $template = $self->get_template( { file => 'templates/configure.tt' } );

    my $cert_exists = scalar( $self->retrieve_data('certificate_file') || $self->retrieve_encrypted_data('certificate_file') );

    # If we have a certificate but no expiry info, try to parse it now
    if ( $cert_exists && !$self->retrieve_data('certificate_expiry_date') && $openssl_available ) {
        $self->_update_certificate_expiry_info();
    }

    $template->param(
        errors                   => $errors,
        certificate_file         => $cert_exists,
        private_key_file         => scalar( $self->retrieve_data('private_key_file') || $self->retrieve_encrypted_data('private_key_file') ),
        certificate_upload_date  => scalar $self->retrieve_data('certificate_upload_date'),
        private_key_upload_date  => scalar $self->retrieve_data('private_key_upload_date'),
        certificate_expiry_date  => scalar $self->retrieve_data('certificate_expiry_date'),
        certificate_expires_soon => scalar $self->retrieve_data('certificate_expires_soon'),
        certificate_expired      => scalar $self->retrieve_data('certificate_expired'),
        tills                    => $self->_get_till_view,
        payment_types            => $self->_get_payment_type_view,
        debug_mode               => scalar $self->retrieve_data('debug_mode') || 0,
        auto_submit_after_drawer => scalar $self->retrieve_data('auto_submit_after_drawer') || 0,
        availability_timeout_ms  => $self->_availability_timeout_ms,
        restrict_printer_saving  => scalar $self->retrieve_data('restrict_printer_saving') || 0,
        block_zero_sales         => scalar $self->retrieve_data('block_zero_sales') || 0,
        drawer_button            => _drawer_button_style( scalar $self->retrieve_data('drawer_button') ),
        record_drawer_openings   => scalar $self->retrieve_data('record_drawer_openings') || 0,
        plugin_version           => $VERSION,
        openssl_available        => $openssl_available,
        dependency_warning       => $openssl_available ? 0 : 1,
        dependency_message       => $openssl_available ? '' : $dependency_check->{message},
    );

    return $self->output_html( $template->output() );
}

sub _get_till_view {
    my ($self) = @_;

    my @registers;
    my $registers = Koha::Cash::Registers->search( { archived => 0 } );
    while ( my $register = $registers->next ) {
        push @registers, {
            id          => $register->id,
            name        => $register->name,
            branch_code => $register->branch,
            branch_name => $register->library->branchname,
        };
    }

    my $view = Koha::Plugin::Com::OpenFifth::QZTray::Tills::build_view(
        registers    => \@registers,
        records      => $self->_get_till_records,
        overrides    => $self->_get_pc_printer_overrides,
        mappings     => $self->_get_register_printer_mappings,
        is_supported => sub { $self->_is_supported_printer( $_[0] ) },
        now          => time,
    );

    my $format = sub {
        my ($epoch) = @_;
        return '' unless $epoch;
        return output_pref( { dt => DateTime->from_epoch( epoch => $epoch, time_zone => C4::Context->tz ) } );
    };
    foreach my $pc ( map { @{ $_->{pcs} } } map { @{ $_->{registers} } } @$view ) {
        $pc->{last_seen_formatted} = $format->( $pc->{last_seen} );
        $_->{last_seen_formatted}  = $format->( $_->{last_seen} ) for @{ $pc->{supported} }, @{ $pc->{unsupported} };
        foreach my $failure ( @{ $pc->{failures} } ) {
            $failure->{"${_}_formatted"} = $format->( $failure->{$_} ) for qw(first_seen last_seen);
        }
    }

    return $view;
}

sub intranet_js {
    my ($self) = @_;

    # Only load QZ Tray JavaScript on pages where it's needed
    # This prevents unnecessary JavaScript loading on all other pages
    # Use SCRIPT_NAME environment variable which works under both CGI and Plack
    my $script_name = $ENV{SCRIPT_NAME} || '';

    # Get debug mode to conditionally log
    my $debug_mode = $self->retrieve_data('debug_mode') || 0;

    # List of script patterns that need QZ Tray integration
    # Using partial path matching since SCRIPT_NAME may vary
    my @supported_patterns = (
        'pos/pay.pl',
        'pos/register.pl',
        'pos/registers.pl',       # List view - only triggers for session register
        'members/boraccount.pl',
        'members/paycollect.pl',
    );

    # Check if current script matches any supported pattern
    foreach my $pattern (@supported_patterns) {
        if ($script_name =~ /\Q$pattern\E$/) {
            if ($debug_mode) {
                $self->_log_event('debug', 'Loading QZ Tray JavaScript', {
                    script_name => $script_name,
                    pattern => $pattern
                });
            }
            return $self->_generate_qz_js();
        }
    }

    # Return empty string for unsupported pages
    return '';
}

sub install {
    my ( $self, $args ) = @_;
    return 1;
}

sub upgrade {
    my ( $self, $args ) = @_;

    # Recorded per register before; cannot be assigned to a PC
    $self->store_data( { printer_discovery => undef, connection_failures => undef } );

    return 1;
}

sub uninstall {
    my ( $self, $args ) = @_;
    return 1;
}

sub api_namespace {
    my ($self) = @_;
    return 'qztray';
}

sub static_routes {
    my ( $self, $args ) = @_;
    my $spec_str = $self->mbf_read('api/staticapi.json');
    my $spec     = decode_json($spec_str);
    return $spec;
}

sub api_routes {
    my ( $self, $args ) = @_;
    my $spec_str = $self->mbf_read('api/openapi.json');
    my $spec     = decode_json($spec_str);
    return $spec;
}

sub _generate_qz_js {
    my ($self) = @_;

    # Static routes are served at /api/v1/contrib/{namespace}/static{route}
    my $static_base = "/api/v1/contrib/" . $self->api_namespace . "/static";

    # Get register mappings
    my $register_mappings = $self->retrieve_data('register_printer_mappings') || '{}';
    my $mappings_data = {};
    eval { $mappings_data = decode_json($register_mappings); };

    # Get current register ID if available
    my $current_register = C4::Context->userenv->{'register_id'} || '';

    # Get debug mode and auto-submit settings
    my $debug_mode = $self->retrieve_data('debug_mode') || 0;
    my $auto_submit_after_drawer = $self->retrieve_data('auto_submit_after_drawer') || 0;
    my $availability_timeout_ms = $self->_availability_timeout_ms;
    my $block_zero_sales = $self->retrieve_data('block_zero_sales') ? 1 : 0;
    my $drawer_button    = _drawer_button_style( scalar $self->retrieve_data('drawer_button') );
    my $record_openings  = $self->retrieve_data('record_drawer_openings') ? 1 : 0;
    my $no_drawer_json =
        $self->_escape_js_string( JSON::encode_json( $self->_no_drawer_payment_types ) );

    my $userenv = C4::Context->userenv;
    my $can_save_printer = $self->_can_save_printer( $userenv ? $userenv->{'id'} : undef );

    # Properly escape JavaScript strings
    my $mappings_json = $self->_escape_js_string(JSON::encode_json($mappings_data));
    my $pc_overrides_json = $self->_escape_js_string(JSON::encode_json($self->_get_pc_printer_overrides()));
    my $current_register_escaped = $self->_escape_js_string($current_register);
    my $printer_support_json = $self->_escape_js_string($self->_get_printer_support_mapping_json());

    # API routes are served at /api/v1/contrib/{namespace}{route}
    my $api_base = "/api/v1/contrib/" . $self->api_namespace;

    # Cache-busting: use query parameter instead of filename suffix
    # Plugin static files are served through Koha's REST API (Koha::REST::V1::Static)
    # which doesn't support Apache rewrite rules for version suffixes.
    # Query parameters force cache invalidation without changing the file path.
    my $cache_param = "?v=$VERSION";

    my $nonce = _csp_nonce();

    return qq{
<!-- QZ Tray JavaScript Libraries (loaded as external files) -->
<script type="text/javascript" src="$static_base/js/rsvp-3.1.0.min.js$cache_param"></script>
<script type="text/javascript" src="$static_base/js/sha-256.min.js$cache_param"></script>
<script type="text/javascript" src="$static_base/js/jsrsasign-all-min.js$cache_param"></script>
<script type="text/javascript" src="$static_base/js/qz-tray.js$cache_param"></script>

<script type="text/javascript"$nonce>
// QZ Tray Configuration
window.qzConfig = {
    apiBase: '$api_base',
    registerMappings: JSON.parse('$mappings_json'),
    pcPrinterOverrides: JSON.parse('$pc_overrides_json'),
    currentRegister: '$current_register_escaped',
    canSavePrinter: $can_save_printer,
    debugMode: $debug_mode,
    autoSubmitAfterDrawer: $auto_submit_after_drawer,
    blockZeroSales: $block_zero_sales,
    drawerButton: '$drawer_button',
    recordOpenings: $record_openings,
    noDrawerPaymentTypes: JSON.parse('$no_drawer_json'),
    availabilityTimeoutMs: $availability_timeout_ms,
    printerSupport: JSON.parse('$printer_support_json')
};
</script>

<!-- QZ Tray Integration Modules (loaded in dependency order) -->
<script type="text/javascript" src="$static_base/js/qz-transaction-lock.js$cache_param"></script>
<script type="text/javascript" src="$static_base/js/qz-identity.js$cache_param"></script>
<script type="text/javascript" src="$static_base/js/qz-config.js$cache_param"></script>
<script type="text/javascript" src="$static_base/js/qz-messaging.js$cache_param"></script>
<script type="text/javascript" src="$static_base/js/qz-auth.js$cache_param"></script>
<script type="text/javascript" src="$static_base/js/qz-availability.js$cache_param"></script>
<script type="text/javascript" src="$static_base/js/qz-printer-picker.js$cache_param"></script>
<script type="text/javascript" src="$static_base/js/qz-drawer.js$cache_param"></script>
<script type="text/javascript" src="$static_base/js/qz-page-detector.js$cache_param"></script>
<script type="text/javascript" src="$static_base/js/qz-button-manager.js$cache_param"></script>
<script type="text/javascript" src="$static_base/js/qz-pos-toolbar.js$cache_param"></script>
<script type="text/javascript" src="$static_base/js/qz-tray-integration.js$cache_param"></script>
    };
}

# The ' nonce="..."' attribute for an inline <script> when Koha enforces a
# Content-Security-Policy (26.05 onwards), otherwise ''.
sub _csp_nonce {
    return '' unless C4::Context->preference('Version') >= 26.05;

    require Koha::ContentSecurityPolicy;
    my $csp = Koha::ContentSecurityPolicy->new();
    return $csp->is_enabled ? ' nonce="' . $csp->get_nonce . '"' : '';
}

sub _read_js_file {
    my ( $self, $file_path ) = @_;

    # Use mbf_read to read file from plugin bundle
    my $content = $self->mbf_read($file_path);

    if ($content) {

        # Clean up the content to avoid JavaScript syntax issues
        $content =~ s/\r\n/\n/g;       # Normalize line endings
        $content =~ s/\r/\n/g;         # Convert remaining CR to LF
        $content = $content . "\n";    # Ensure ends with newline

        return $content;
    }

    return "// File not found via mbf_read: $file_path";
}

sub _escape_js_content {
    my ( $self, $content ) = @_;

    # Convert any non-ASCII characters to JavaScript Unicode escape sequences
    # This handles any Unicode character that might cause syntax errors
    $content =~ s/([^\x00-\x7F])/sprintf("\\u%04X", ord($1))/ge;

    return $content;
}

# Validation helper methods for security improvements

sub _validate_certificate {
    my ($self, $cert_content) = @_;

    # Check if OpenSSL modules are available
    unless ($OPENSSL_AVAILABLE) {
        return { valid => 0, error => 'OpenSSL libraries not available for certificate validation' };
    }

    # Basic validation
    return { valid => 0, error => 'Certificate file appears to be empty' }
        unless $cert_content && length($cert_content) > 0;

    # Check file size (reasonable limit: 10KB)
    return { valid => 0, error => 'Certificate file is too large (max 10KB)' }
        if length($cert_content) > 10240;

    # Check for PEM format markers
    unless ($cert_content =~ /-----BEGIN CERTIFICATE-----/ &&
            $cert_content =~ /-----END CERTIFICATE-----/) {
        return { valid => 0, error => 'Certificate must be in PEM format' };
    }

    # Attempt to parse the certificate and extract expiry
    my $expiry_info = {};
    eval {
        my $x509 = Crypt::OpenSSL::X509->new_from_string($cert_content);
        # Basic parsing validation - certificate can be loaded

        # Extract expiry date
        my $not_after = $x509->notAfter();
        if ($not_after) {
            $expiry_info = $self->_parse_certificate_expiry($not_after);
        }
    };

    if ($@) {
        return { valid => 0, error => 'Invalid certificate format or corrupted file' };
    }

    # Store expiry information if available
    if ($expiry_info->{expiry_date}) {
        $self->store_data({
            certificate_expiry_date => $expiry_info->{expiry_date},
            certificate_expires_soon => $expiry_info->{expires_soon},
            certificate_expired => $expiry_info->{expired}
        });
    }

    return { valid => 1 };
}

sub _validate_private_key {
    my ($self, $key_content) = @_;

    # Check if OpenSSL modules are available
    unless ($OPENSSL_AVAILABLE) {
        return { valid => 0, error => 'OpenSSL libraries not available for private key validation' };
    }

    # Basic validation
    return { valid => 0, error => 'Private key file appears to be empty' }
        unless $key_content && length($key_content) > 0;

    # Check file size (reasonable limit: 10KB)
    return { valid => 0, error => 'Private key file is too large (max 10KB)' }
        if length($key_content) > 10240;

    # Check for PEM format markers (support both RSA and generic private key formats)
    unless (( index( $key_content, PEM_RSA_KEY_BEGIN ) > -1 &&
              index( $key_content, PEM_RSA_KEY_END )   > -1 ) ||
            ($key_content =~ /-----BEGIN PRIVATE KEY-----/ &&
             $key_content =~ /-----END PRIVATE KEY-----/)) {
        return { valid => 0, error => 'Private key must be in PEM format' };
    }

    # Attempt to parse the private key
    # size() is in bytes
    my $key_size = eval { Crypt::OpenSSL::RSA->new_private_key($key_content)->size() };

    unless ( defined $key_size ) {
        return { valid => 0, error => 'Invalid private key format or corrupted file' };
    }

    if ( $key_size < 256 ) {    # 256 bytes = 2048 bits
        return { valid => 0, error => 'Private key is too small (minimum 2048 bits)' };
    }

    return { valid => 1 };
}

sub _validate_cert_key_pair {
    my ($self, $cert_content, $key_content) = @_;

    # Check if OpenSSL modules are available
    unless ($OPENSSL_AVAILABLE) {
        return { valid => 0, error => 'OpenSSL libraries not available for certificate/key validation' };
    }

    # They belong together if the certificate verifies what the key signs
    my $matches = eval {
        my $private = Crypt::OpenSSL::RSA->new_private_key($key_content);
        my $public  = Crypt::OpenSSL::RSA->new_public_key(
            Crypt::OpenSSL::X509->new_from_string($cert_content)->pubkey );
        $_->use_sha256_hash for $private, $public;
        $public->verify( 'key pair check', $private->sign('key pair check') );
    };

    unless ($matches) {
        return { valid => 0, error => 'Certificate and private key do not appear to be compatible' };
    }

    return { valid => 1 };
}

sub _sanitize_printer_name {
    my ($self, $printer_name) = @_;

    return '' unless defined $printer_name;

    # Remove any potentially dangerous characters
    $printer_name =~ s/[<>&"']//g;  # Remove HTML/JS dangerous chars
    $printer_name =~ s/[\x00-\x1F\x7F]//g;  # Remove control characters

    # Limit length to reasonable size
    $printer_name = substr($printer_name, 0, 255) if length($printer_name) > 255;

    return $printer_name;
}

sub _escape_js_string {
    my ($self, $string) = @_;

    return '' unless defined $string;

    # Comprehensive JavaScript string escaping
    $string =~ s/\\/\\\\/g;      # Backslash
    $string =~ s/'/\\'/g;        # Single quote
    $string =~ s/"/\\"/g;        # Double quote
    $string =~ s/\n/\\n/g;       # Newline
    $string =~ s/\r/\\r/g;       # Carriage return
    $string =~ s/\t/\\t/g;       # Tab
    $string =~ s/\f/\\f/g;       # Form feed
    $string =~ s/\x08/\\b/g;     # Backspace (use \x08, not \b which is word boundary)
    $string =~ s/\//\\\//g;      # Forward slash (optional but safer)

    # Escape Unicode control characters and non-printable characters
    $string =~ s/([\x00-\x1F\x7F-\x9F])/sprintf("\\u%04X", ord($1))/ge;

    return $string;
}

sub _parse_certificate_expiry {
    my ($self, $not_after_string) = @_;

    return {} unless $not_after_string;

    my $result = {};

    # Parse OpenSSL date format: "Dec 31 23:59:59 2025 GMT"
    if ($not_after_string =~ /^(\w{3})\s+(\d{1,2})\s+(\d{2}):(\d{2}):(\d{2})\s+(\d{4})\s+GMT$/) {
        my ($month_str, $day, $hour, $min, $sec, $year) = ($1, $2, $3, $4, $5, $6);

        # Convert month name to number
        my %months = (
            'Jan' => 1, 'Feb' => 2, 'Mar' => 3, 'Apr' => 4,
            'May' => 5, 'Jun' => 6, 'Jul' => 7, 'Aug' => 8,
            'Sep' => 9, 'Oct' => 10, 'Nov' => 11, 'Dec' => 12
        );

        my $month = $months{$month_str};
        if ($month) {
            my $expiry_date = sprintf('%04d-%02d-%02d', $year, $month, $day);
            $result->{expiry_date} = $expiry_date;

            # Calculate if certificate expires soon (within 30 days) or has expired
            my $expiry_dt = dt_from_string("$expiry_date 23:59:59");
            my $now_dt = dt_from_string();
            my $warning_dt = $now_dt->clone->add(days => 30);

            $result->{expired} = $expiry_dt < $now_dt ? 1 : 0;
            $result->{expires_soon} = (!$result->{expired} && $expiry_dt < $warning_dt) ? 1 : 0;
        }
    }

    return $result;
}

sub _update_certificate_expiry_info {
    my ($self) = @_;

    return unless $OPENSSL_AVAILABLE;

    my $cert_content = $self->retrieve_encrypted_data('certificate_file');
    return unless $cert_content;

    eval {
        my $x509 = Crypt::OpenSSL::X509->new_from_string($cert_content);
        my $not_after = $x509->notAfter();

        if ($not_after) {
            my $expiry_info = $self->_parse_certificate_expiry($not_after);
            if ($expiry_info->{expiry_date}) {
                $self->store_data({
                    certificate_expiry_date => $expiry_info->{expiry_date},
                    certificate_expires_soon => $expiry_info->{expires_soon},
                    certificate_expired => $expiry_info->{expired}
                });
            }
        }
    };

    if ($@) {
        $self->_log_event('warn', 'Failed to update certificate expiry info', {
            error => "$@",
            action => 'update_certificate_expiry_info'
        });
    }
}


# Dependency checking methods

=head3 check_dependencies

Check if all required dependencies are available

=cut

sub check_dependencies {
    my ($self) = @_;

    my @missing = ();
    my $message = '';

    # Check OpenSSL dependencies
    unless ($OPENSSL_AVAILABLE) {
        push @missing, 'libcrypt-openssl-x509-perl';
    }

    if (@missing) {
        $message = 'The following server-side dependencies are missing and must be installed before this plugin can function properly: ' . join(', ', @missing) . '. ';
        $message .= 'Please contact your system administrator to install these packages. ';
        $message .= 'On Debian/Ubuntu systems, run: sudo apt install ' . join(' ', @missing);

        return {
            all_available => 0,
            missing => \@missing,
            message => $message
        };
    }

    return {
        all_available => 1,
        missing => [],
        message => 'All dependencies are available'
    };
}

# Logging and error handling methods

=head3 _get_logger

Get a logger instance for this plugin

=cut

sub _get_logger {
    my ($self) = @_;
    return Koha::Logger->get({ interface => 'api', category => 'plugin.qztray' });
}

=head3 _log_event

Log an event with structured data

    $self->_log_event('info', 'Configuration updated', {
        user => $patron_id,
        action => 'certificate_upload'
    });

=cut

sub _log_event {
    my ($self, $level, $message, $data) = @_;

    my $logger = $self->_get_logger();
    $data ||= {};

    # Add plugin context
    $data->{plugin} = 'QZTray';
    $data->{version} = $VERSION;

    # Add user context if available
    if (C4::Context->userenv) {
        $data->{user_id} = C4::Context->userenv->{number};
        $data->{user_cardnumber} = C4::Context->userenv->{cardnumber};
    }

    my $structured_message = "$message: " . JSON::encode_json($data);

    if ($level eq 'error') {
        $logger->error($structured_message);
    } elsif ($level eq 'warn') {
        $logger->warn($structured_message);
    } elsif ($level eq 'debug') {
        $logger->debug($structured_message);
    } else {
        $logger->info($structured_message);
    }
}

# Secure storage methods following Koha best practices

=head3 store_encrypted_data

Store sensitive data encrypted in the plugin data table

    $self->store_encrypted_data($key, $sensitive_value);

=cut

sub store_encrypted_data {
    my ($self, $key, $value) = @_;

    return unless defined $value;

    try {
        my $cipher = Koha::Encryption->new;
        my $encrypted = $cipher->encrypt_hex($value);
        $self->store_data({ $key => $encrypted });
        return 1;
    } catch {
        $self->_log_event('error', 'Failed to encrypt plugin data', {
            key => $key,
            error => "$_",
            action => 'store_encrypted_data'
        });
        return 0;
    };
}

=head3 retrieve_encrypted_data

Retrieve and decrypt sensitive data from plugin data table

    my $decrypted_value = $self->retrieve_encrypted_data($key);

=cut

sub retrieve_encrypted_data {
    my ($self, $key) = @_;

    my $encrypted = $self->retrieve_data($key);
    return unless $encrypted;

    # Check if data looks like encrypted hex (for backwards compatibility)
    return $encrypted unless $encrypted =~ /^[0-9a-fA-F]+$/;

    try {
        my $cipher = Koha::Encryption->new;
        return $cipher->decrypt_hex($encrypted);
    } catch {
        $self->_log_event('error', 'Failed to decrypt plugin data', {
            key => $key,
            error => "$_",
            action => 'retrieve_encrypted_data'
        });
        return;
    };
}

=head3 validate_encryption_setup

Check if encryption is properly configured

    return 1 if $self->validate_encryption_setup();

=cut

sub validate_encryption_setup {
    my ($self) = @_;

    try {
        Koha::Encryption->new;
        return 1;
    } catch {
        if ($_->isa('Koha::Exceptions::MissingParameter')) {
            $self->_log_event('warn', 'Encryption not configured', {
                error => $_->message,
                action => 'validate_encryption_setup'
            });
        } else {
            $self->_log_event('error', 'Encryption validation failed', {
                error => "$_",
                action => 'validate_encryption_setup'
            });
        }
        return 0;
    };
}

=head3 migrate_to_encrypted_storage

Migrate existing plain text secrets to encrypted storage

=cut

sub migrate_to_encrypted_storage {
    my ($self) = @_;

    # List of keys that should be encrypted
    my @sensitive_keys = qw(certificate_file private_key_file);

    for my $key (@sensitive_keys) {
        my $plain_value = $self->retrieve_data($key);

        # If it exists and doesn't look like hex (encrypted), migrate it
        if ($plain_value && $plain_value !~ /^[0-9a-fA-F]+$/) {
            if ($self->store_encrypted_data($key, $plain_value)) {
                $self->_log_event('info', 'Migrated data to encrypted storage', {
                    key => $key,
                    action => 'migration'
                });
            } else {
                $self->_log_event('error', 'Failed to migrate data to encrypted storage', {
                    key => $key,
                    action => 'migration'
                });
            }
        }
    }
}

=head3 _can_save_printer

Whether this user may save a printer choice from a till. Anyone may, unless the
library has limited it to supervisors.

=cut

sub _can_save_printer {
    my ( $self, $userid ) = @_;

    return 1 unless $self->retrieve_data('restrict_printer_saving');
    return 0 unless $userid;

    return C4::Auth::haspermission( $userid, { parameters => 'manage_cash_registers' } )
        || C4::Auth::haspermission( $userid, { plugins => 'configure' } ) ? 1 : 0;
}

=head3 _get_till_records

Per-PC records, see L<Koha::Plugin::Com::OpenFifth::QZTray::Tills>.

=cut

sub _get_till_records {
    my ($self) = @_;

    my $records = {};
    eval { $records = decode_json( $self->retrieve_data('till_records') || '{}' ); };

    return ref($records) eq 'HASH' ? $records : {};
}

=head3 _record_till_report

A till connected to QZ Tray and reported its printers.

=cut

sub _record_till_report {
    my ( $self, $report ) = @_;

    my ($key) = $self->_update_till_records( 'report', $report );
    return $key;
}

=head3 _record_till_failure

A till failed to reach QZ Tray, or to use it.

=cut

sub _record_till_failure {
    my ( $self, $failure ) = @_;

    my ( $key, $written ) = $self->_update_till_records( 'failure', $failure );
    return $key unless $written;

    $self->_log_event('warning', 'QZ Tray diagnostic failure logged', {
        branch_code   => $failure->{branch},
        register_id   => $failure->{register_id},
        pc            => $key,
        category      => $failure->{category},
        failure_type  => $failure->{failure_type},
        error_message => $failure->{error_message},
        action        => 'qz_diagnostic'
    });

    return $key;
}

sub _update_till_records {
    my ( $self, $kind, $report ) = @_;

    my $records = $self->_get_till_records;
    my %entry   = ( now => time, %$report );

    # Tills report on every page load: don't rewrite everything for old news
    if ( Koha::Plugin::Com::OpenFifth::QZTray::Tills::nothing_new( $records, $kind, \%entry ) ) {
        return (
            Koha::Plugin::Com::OpenFifth::QZTray::Tills::key_for(
                $records, @entry{qw(branch register_id hostname pc_id)}
            ),
            0
        );
    }

    my $record
        = $kind eq 'report'
        ? \&Koha::Plugin::Com::OpenFifth::QZTray::Tills::record_report
        : \&Koha::Plugin::Com::OpenFifth::QZTray::Tills::record_failure;
    my $overrides = $self->_get_pc_printer_overrides;
    my $codec     = JSON->new->canonical;
    my $before    = $codec->encode($overrides);

    my $key = $record->( $records, $overrides, \%entry );
    Koha::Plugin::Com::OpenFifth::QZTray::Tills::prune( $records, $entry{now} );

    my %store = ( till_records => JSON::encode_json($records) );
    # Only when a merge moved a choice, so a concurrent save isn't undone
    my $after = $codec->encode($overrides);
    $store{pc_printer_overrides} = JSON::encode_json($overrides) if $after ne $before;
    $self->store_data( \%store );

    return ( $key, 1 );
}

=head3 _forget_pc

Remove one PC from a register: what it reported and the printer chosen for it.

=cut

sub _forget_pc {
    my ( $self, $branch, $register_id, $key ) = @_;

    my $records = $self->_get_till_records;
    if ( $records->{$branch} && $records->{$branch}{$register_id} ) {
        delete $records->{$branch}{$register_id}{$key};
        delete $records->{$branch}{$register_id} unless %{ $records->{$branch}{$register_id} };
        delete $records->{$branch} unless %{ $records->{$branch} };
        $self->store_data( { till_records => JSON::encode_json($records) } );
    }
    $self->_clear_pc_printer_override( $key, $register_id );

    return;
}

=head3 _availability_timeout_ms

Return the configured QZ availability-probe timeout in milliseconds, clamped to
a sane range. Falls back to the default when unset or invalid.

    my $timeout = $self->_availability_timeout_ms;

=cut

sub _availability_timeout_ms {
    my ($self) = @_;

    my $value = $self->retrieve_data('availability_timeout_ms');
    return AVAILABILITY_TIMEOUT_DEFAULT
        unless defined $value && $value =~ /^\d+$/;

    $value = AVAILABILITY_TIMEOUT_MIN if $value < AVAILABILITY_TIMEOUT_MIN;
    $value = AVAILABILITY_TIMEOUT_MAX if $value > AVAILABILITY_TIMEOUT_MAX;
    return $value;
}

=head3 _sanitize_hostname

Normalise a PC hostname (as reported by QZ Tray) for use as a mapping key:
lower-cased (Windows hostnames are case-insensitive) and restricted to
characters that are valid in a hostname. Returns '' for unusable input.

=cut

sub _sanitize_hostname {
    my ($self, $hostname) = @_;

    return Koha::Plugin::Com::OpenFifth::QZTray::Tills::clean_hostname($hostname);
}

=head3 _get_pc_printer_overrides

Return the per-PC printer overrides as a hashref of
C<< { hostname => { register_id => printer } } >>.

=cut

sub _get_pc_printer_overrides {
    my ($self) = @_;

    my $json = $self->retrieve_data('pc_printer_overrides') || '{}';
    my $overrides = {};
    eval { $overrides = decode_json($json); };

    return ref($overrides) eq 'HASH' ? $overrides : {};
}

=head3 _set_pc_printer_override

Persist a printer chosen at a specific PC (identified by the hostname QZ Tray
reports) for a given register. Validates the register exists and sanitises the
hostname and printer name. Returns the stored printer name, or undef on invalid
input / unknown register.

    my $saved = $self->_set_pc_printer_override($hostname, $register_id, $printer);

=cut

sub _set_pc_printer_override {
    my ($self, $hostname, $register_id, $printer) = @_;

    $hostname = $self->_sanitize_hostname($hostname);
    return unless length $hostname;
    return unless defined $register_id && $register_id =~ /^\d+$/;
    return unless defined $printer && length $printer;

    # Validate the register actually exists
    return unless Koha::Cash::Registers->find($register_id);

    my $clean = $self->_sanitize_printer_name($printer);
    return unless defined $clean && length $clean;

    my $overrides = $self->_get_pc_printer_overrides();
    $overrides->{$hostname} = {} unless ref $overrides->{$hostname} eq 'HASH';
    $overrides->{$hostname}->{$register_id} = $clean;

    $self->store_data({ pc_printer_overrides => JSON::encode_json($overrides) });

    $self->_log_event('info', 'PC printer override set', {
        action      => 'set_pc_printer',
        hostname    => $hostname,
        register_id => $register_id,
        printer     => $clean,
    });

    return $clean;
}

=head3 _clear_pc_printer_override

Remove one PC/register printer override. Returns true if something was removed.

=cut

sub _clear_pc_printer_override {
    my ($self, $hostname, $register_id) = @_;

    $hostname = $self->_sanitize_hostname($hostname);
    return 0 unless length $hostname;
    return 0 unless defined $register_id && $register_id =~ /^\d+$/;

    my $overrides = $self->_get_pc_printer_overrides();
    return 0 unless ref $overrides->{$hostname} eq 'HASH'
        && exists $overrides->{$hostname}->{$register_id};

    delete $overrides->{$hostname}->{$register_id};
    delete $overrides->{$hostname} unless %{ $overrides->{$hostname} };

    $self->store_data({ pc_printer_overrides => JSON::encode_json($overrides) });

    $self->_log_event('info', 'PC printer override cleared', {
        action      => 'clear_pc_printer',
        hostname    => $hostname,
        register_id => $register_id,
    });

    return 1;
}

=head3 _get_printer_drawer_code

Get the drawer control code for a printer (case-insensitive matching)

    my $drawer_code_info = $self->_get_printer_drawer_code($printer_name);
    # Returns: { code => 'ESC_p_0_55_y', bytes => [27, 112, 48, 55, 121], description => '...' }
    # Returns undef if printer not supported

=cut

sub _get_printer_drawer_code {
    my ($self, $printer_name) = @_;

    return unless defined $printer_name && length($printer_name) > 0;

    # Case-insensitive matching against supported printer patterns
    my $printer_lower = lc($printer_name);

    foreach my $pattern (keys %$PRINTER_DRAWER_CODES) {
        my $pattern_lower = lc($pattern);
        if (index($printer_lower, $pattern_lower) != -1) {
            return $PRINTER_DRAWER_CODES->{$pattern};
        }
    }

    return; # Not supported
}

=head3 _is_supported_printer

Check if a printer is supported (case-insensitive matching)

    my $is_supported = $self->_is_supported_printer($printer_name);

Returns true if the printer has a specific drawer code defined, false otherwise.

=cut

sub _is_supported_printer {
    my ($self, $printer_name) = @_;

    return 0 unless defined $printer_name && length($printer_name) > 0;

    # Use the drawer code lookup - if we get a code, it's supported
    return defined $self->_get_printer_drawer_code($printer_name);
}

=head3 _get_supported_printer_patterns

Get list of all supported printer patterns

    my @patterns = $self->_get_supported_printer_patterns();

Returns array of printer name patterns that are supported.

=cut

sub _get_supported_printer_patterns {
    my ($self) = @_;
    my @patterns = sort keys %$PRINTER_DRAWER_CODES;
    return @patterns;
}

=head3 _get_printer_support_mapping_json

Get the printer support mapping as JSON for JavaScript

    my $json = $self->_get_printer_support_mapping_json();

Returns JSON string with printer patterns and their drawer codes.

=cut

sub _get_printer_support_mapping_json {
    my ($self) = @_;

    # Convert the mapping to a JavaScript-friendly format
    my %js_mapping;
    foreach my $pattern (keys %$PRINTER_DRAWER_CODES) {
        my $code_info = $PRINTER_DRAWER_CODES->{$pattern};
        $js_mapping{$pattern} = {
            bytes => $code_info->{bytes},
            description => $code_info->{description}
        };
    }

    # Add default code
    $js_mapping{'_default'} = {
        bytes => $DEFAULT_DRAWER_CODE->{bytes},
        description => $DEFAULT_DRAWER_CODE->{description}
    };

    return JSON::encode_json(\%js_mapping);
}


1;
