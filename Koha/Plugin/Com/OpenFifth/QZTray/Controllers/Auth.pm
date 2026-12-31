package Koha::Plugin::Com::OpenFifth::QZTray::Controllers::Auth;

use Modern::Perl;
use Mojo::Base 'Mojolicious::Controller';
use Try::Tiny;
use MIME::Base64;
use C4::Auth ();
use Koha::Token;
use Koha::Plugin::Com::OpenFifth::QZTray::Openings;

# Optional dependency - gracefully handle missing OpenSSL modules, same guard
# as QZTray.pm. Needed at runtime for RSA signing only; a hard, unconditional
# "use" here would fail compilation (and the plugin store's perl_syntax
# check) on any install/checkout without the OpenSSL Perl bindings.
our $OPENSSL_AVAILABLE = 1;
eval {
    require Crypt::OpenSSL::RSA;
    1;
} or do {
    $OPENSSL_AVAILABLE = 0;
};

sub getCertificate {
    my $c = shift->openapi->valid_input or return;

    try {
        my $plugin      = Koha::Plugin::Com::OpenFifth::QZTray->new();
        my $certificate = $plugin->retrieve_encrypted_data('certificate_file');

        unless ($certificate) {
            return $c->render(
                json => {
                    error => 'Certificate not configured',
                    error_code => 'CERTIFICATE_NOT_CONFIGURED'
                },
                status  => 404
            );
        }

        return $c->render(
            text   => $certificate,
            status => 200
        );
    }
    catch {
        my $plugin = Koha::Plugin::Com::OpenFifth::QZTray->new();
        $plugin->_log_event('error', 'Certificate retrieval failed', {
            error => "$_",
            action => 'getCertificate',
            endpoint => '/certificate'
        });
        return $c->render(
            json => {
                error => 'Internal server error',
                error_code => 'CERTIFICATE_RETRIEVAL_FAILED'
            },
            status  => 500
        );
    };
}

sub signMessage {
    my $c = shift->openapi->valid_input or return;

    try {
        my $plugin          = Koha::Plugin::Com::OpenFifth::QZTray->new();
        my $private_key_pem = $plugin->retrieve_encrypted_data('private_key_file');

        unless ($private_key_pem) {
            return $c->render(
                json => {
                    error => 'Private key not configured',
                    error_code => 'PRIVATE_KEY_NOT_CONFIGURED'
                },
                status  => 404
            );
        }

        my $body    = $c->validation->param('body');
        my $message = $body->{message};

        unless ($message) {
            return $c->render(
                json => {
                    error => 'Missing message parameter',
                    error_code => 'MESSAGE_PARAMETER_MISSING'
                },
                status  => 400
            );
        }

        unless ($OPENSSL_AVAILABLE) {
            return $c->render(
                json => {
                    error => 'Server-side OpenSSL libraries not available for signing',
                    error_code => 'OPENSSL_NOT_AVAILABLE'
                },
                status  => 503
            );
        }

        # Use Crypt::OpenSSL::RSA for proper RSA signing
        my $rsa = Crypt::OpenSSL::RSA->new_private_key($private_key_pem);
        $rsa->use_sha1_hash();    # QZ Tray uses SHA1

        # Sign the message
        my $signature     = $rsa->sign($message);
        my $signature_b64 = encode_base64( $signature, '' );    # No line breaks

        unless ($signature_b64) {
            die "Failed to generate signature";
        }

        return $c->render(
            text   => $signature_b64,
            status => 200
        );
    }
    catch {
        my $plugin = Koha::Plugin::Com::OpenFifth::QZTray->new();
        $plugin->_log_event('error', 'Message signing failed', {
            error => "$_",
            action => 'signMessage',
            endpoint => '/sign'
        });
        return $c->render(
            json => {
                error => 'Signing failed: ' . $_,
                error_code => 'MESSAGE_SIGNING_FAILED'
            },
            status  => 500
        );
    };
}

sub logError {
    my $c = shift->openapi->valid_input or return;

    try {
        my $plugin = Koha::Plugin::Com::OpenFifth::QZTray->new();
        my $body   = $c->validation->param('body');

        # Extract error details
        my $error_message = $body->{error} || 'Unknown error';
        my $context       = $body->{context} || 'unknown_context';
        my $user_agent    = $body->{user_agent} || 'unknown_user_agent';
        my $page_url      = $body->{page_url} || 'unknown_url';

        # Validate required fields
        unless ($error_message) {
            return $c->render(
                json => {
                    error => 'Missing required field: error',
                    error_code => 'MISSING_ERROR_MESSAGE'
                },
                status => 400
            );
        }

        # Log the client-side error
        $plugin->_log_event('error', 'Client-side error', {
            client_error => $error_message,
            context => $context,
            user_agent => $user_agent,
            page_url => $page_url,
            timestamp => scalar(localtime()),
            action => 'client_error_log',
            endpoint => '/log-error'
        });

        return $c->render(
            json => {
                status => 'logged'
            },
            status => 200
        );
    }
    catch {
        my $plugin = Koha::Plugin::Com::OpenFifth::QZTray->new();
        $plugin->_log_event('error', 'Error logging client error', {
            error => "$_",
            action => 'logError',
            endpoint => '/log-error'
        });
        return $c->render(
            json => {
                error => 'Failed to log error',
                error_code => 'ERROR_LOGGING_FAILED'
            },
            status => 500
        );
    };
}

# Which branch and register a report belongs to. The register's own branch wins,
# so that the settings page finds the record under it.
sub _till_location {
    my ($register_id) = @_;

    my $userenv = C4::Context->userenv;
    $register_id ||= $userenv ? $userenv->{'register_id'} : '';
    $register_id = '' unless ( $register_id // '' ) =~ /^\d+$/;

    my $register = $register_id ? Koha::Cash::Registers->find($register_id) : undef;
    my $branch   = $register ? $register->branch : $userenv ? $userenv->{'branch'} : undef;

    return ( $branch || 'unknown', $register_id || 'none' );
}

sub logPrinter {
    my $c = shift->openapi->valid_input or return;

    try {
        my $plugin = Koha::Plugin::Com::OpenFifth::QZTray->new();

        my $body = $c->validation->param('body');

        my $printers = $body->{printers} || [];

        # Validate that printers is an array
        unless (ref($printers) eq 'ARRAY') {
            return $c->render(
                json => {
                    error => 'printers field must be an array',
                    error_code => 'INVALID_PRINTERS_FIELD'
                },
                status => 400
            );
        }

        my ( $branch, $register_id ) = _till_location( $body->{register_id} );

        $plugin->_record_till_report({
            branch      => $branch,
            register_id => $register_id,
            pc_id       => $body->{pc_id},
            hostname    => $body->{hostname},
            qz_version  => $body->{qz_version},
            printers    => $printers,
        });

        return $c->render(
            json => {
                status => 'logged'
            },
            status => 200
        );
    }
    catch {
        my $plugin = Koha::Plugin::Com::OpenFifth::QZTray->new();
        $plugin->_log_event('error', 'Error logging printer discovery', {
            error => "$_",
            action => 'logPrinter',
            endpoint => '/log-printer'
        });
        return $c->render(
            json => {
                error => 'Failed to log printer discovery',
                error_code => 'PRINTER_LOGGING_FAILED'
            },
            status => 500
        );
    };
}

sub logConnection {
    my $c = shift->openapi->valid_input or return;

    try {
        my $plugin = Koha::Plugin::Com::OpenFifth::QZTray->new();

        my $body = $c->validation->param('body');

        # Extract diagnostic failure details
        my $category       = $body->{category} || 'connection';
        my $failure_type   = $body->{failure_type} || 'unknown';
        my $error_message  = $body->{error_message} // '';
        my $error_name     = $body->{error_name} // '';
        my $timeout_ms     = $body->{timeout_ms};
        my $secure_context = $body->{secure_context};
        my $printer        = $body->{printer} // '';
        my $user_agent     = $body->{user_agent} || 'unknown_user_agent';
        my $page_url       = $body->{page_url} || 'unknown_url';

        my ( $branch, $register_id ) = _till_location( $body->{register_id} );

        $plugin->_record_till_failure({
            branch         => $branch,
            register_id    => $register_id,
            pc_id          => $body->{pc_id},
            hostname       => $body->{hostname},
            qz_version     => $body->{qz_version},
            category       => $category,
            failure_type   => $failure_type,
            error_message  => $error_message,
            error_name     => $error_name,
            timeout_ms     => $timeout_ms,
            secure_context => $secure_context,
            printer        => $printer,
            user_agent     => $user_agent,
            page_url       => $page_url,
        });

        return $c->render(
            json => {
                status => 'logged'
            },
            status => 200
        );
    }
    catch {
        my $plugin = Koha::Plugin::Com::OpenFifth::QZTray->new();
        $plugin->_log_event('error', 'Error logging connection failure', {
            error => "$_",
            action => 'logConnection',
            endpoint => '/log-connection'
        });
        return $c->render(
            json => {
                error => 'Failed to log connection failure',
                error_code => 'CONNECTION_LOGGING_FAILED'
            },
            status => 500
        );
    };
}

sub setPcPrinter {
    my $c = shift->openapi->valid_input or return;

    try {
        my $plugin = Koha::Plugin::Com::OpenFifth::QZTray->new();
        my $body   = $c->validation->param('body');

        my $hostname    = $body->{hostname};
        my $register_id = $body->{register_id};
        my $printer     = $body->{printer};

        # Fall back to the session register when the client doesn't supply one
        my $userenv = C4::Context->userenv;
        my $session_register_id = $userenv ? ($userenv->{'register_id'} || '') : '';
        $register_id = $session_register_id
            if !defined $register_id || $register_id eq '';

        unless (defined $register_id && $register_id =~ /^\d+$/) {
            return $c->render(
                json => {
                    error => 'Invalid or missing register_id',
                    error_code => 'INVALID_REGISTER_ID'
                },
                status => 400
            );
        }

        my $user = $c->stash('koha.user');
        unless ( $plugin->_can_save_printer( $user ? $user->userid : undef ) ) {
            return $c->render(
                json => {
                    error => 'Only supervisors can save a printer choice',
                    error_code => 'FORBIDDEN'
                },
                status => 403
            );
        }

        my ($branch) = _till_location($register_id);
        my $key = Koha::Plugin::Com::OpenFifth::QZTray::Tills::key_for(
            $plugin->_get_till_records, $branch, $register_id, $hostname, $body->{pc_id} );

        if ( $key eq 'unidentified' ) {
            return $c->render(
                json => {
                    error => 'A hostname or PC ID is required',
                    error_code => 'INVALID_PC'
                },
                status => 400
            );
        }

        unless (defined $printer && length $printer) {
            return $c->render(
                json => {
                    error => 'Missing required field: printer',
                    error_code => 'MISSING_PRINTER'
                },
                status => 400
            );
        }

        my $saved = $plugin->_set_pc_printer_override($key, $register_id, $printer);

        unless (defined $saved) {
            return $c->render(
                json => {
                    error => 'Register not found or printer invalid',
                    error_code => 'REGISTER_NOT_FOUND'
                },
                status => 404
            );
        }

        return $c->render(
            json => {
                status      => 'saved',
                hostname    => $key,
                register_id => $register_id,
                printer     => $saved
            },
            status => 200
        );
    }
    catch {
        my $plugin = Koha::Plugin::Com::OpenFifth::QZTray->new();
        $plugin->_log_event('error', 'Error saving PC printer override', {
            error => "$_",
            action => 'setPcPrinter',
            endpoint => '/set-pc-printer'
        });
        return $c->render(
            json => {
                error => 'Failed to save PC printer override',
                error_code => 'SET_PC_PRINTER_FAILED'
            },
            status => 500
        );
    };
}

=head3 recordOpening

Record that the drawer was opened without a payment. Staff and library come
from the session, never the request. Koha checks no CSRF token on API routes,
so it is checked here.

=cut

sub recordOpening {
    my $c = shift->openapi->valid_input or return;

    return try {
        my $session_id = $c->cookie('CGISESSID');
        unless (
            Koha::Token->new->check_csrf( { session_id => $session_id, token => $c->req->headers->header('CSRF-TOKEN') } )
            )
        {
            return $c->render(
                status => 403,
                json   => { error => 'Wrong CSRF token', error_code => 'WRONG_CSRF_TOKEN' }
            );
        }

        my $body     = $c->validation->param('body');
        my $recorded = Koha::Plugin::Com::OpenFifth::QZTray::Openings::record(
            {
                register_id => $body->{register_id},
                source      => $body->{source},
                sent        => $body->{sent},
                branch      => C4::Auth::get_session($session_id)->param('branch'),
                manager_id  => $c->stash('koha.user')->borrowernumber,
            }
        );
        unless ($recorded) {
            return $c->render(
                status => 400,
                json   => { error => 'Not a cash register of this library', error_code => 'INVALID_REGISTER' }
            );
        }

        return $c->render( status => 201, json => { status => 'recorded' } );
    } catch {
        Koha::Plugin::Com::OpenFifth::QZTray->new()->_log_event(
            'error',
            'Error recording a drawer opening',
            { error => "$_", action => 'recordOpening', endpoint => '/record-opening' }
        );
        return $c->render(
            status => 500,
            json   => { error => 'Failed to record the opening', error_code => 'RECORD_OPENING_FAILED' }
        );
    };
}

1;
