package Koha::Plugin::Com::OpenFifth::QZTray::Controllers::Auth;

use Modern::Perl;
use Mojo::Base 'Mojolicious::Controller';
use Try::Tiny;
use MIME::Base64;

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

sub logPrinter {
    my $c = shift->openapi->valid_input or return;

    try {
        my $plugin = Koha::Plugin::Com::OpenFifth::QZTray->new();

        # Check if discovery mode or debug mode is enabled
        my $discovery_mode = $plugin->retrieve_data('discovery_mode') || 0;
        my $debug_mode = $plugin->retrieve_data('debug_mode') || 0;
        unless ($discovery_mode || $debug_mode) {
            # Neither discovery nor debug mode is enabled, silently succeed without logging
            return $c->render(
                json => {
                    status => 'ignored'
                },
                status => 200
            );
        }

        my $body = $c->validation->param('body');

        # Extract printer discovery details
        my $printers     = $body->{printers} || [];
        my $register_id  = $body->{register_id} || '';
        my $page_url     = $body->{page_url} || 'unknown_url';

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

        # Get branch and register information from session
        my $userenv = C4::Context->userenv;
        my $branch_code = $userenv ? $userenv->{'branch'} : 'unknown';
        my $session_register_id = $userenv ? ($userenv->{'register_id'} || '') : '';

        # Use session register_id if not provided in request
        $register_id = $session_register_id if !$register_id;

        # Get register and branch names for display
        my $register_name = '';
        my $branch_name = '';

        if ($register_id) {
            my $register = Koha::Cash::Registers->find($register_id);
            if ($register) {
                $register_name = $register->name;
                my $library = $register->library;
                $branch_name = $library ? $library->branchname : $branch_code;
            }
        }

        # If no register but we have branch code, get branch name
        if (!$branch_name && $branch_code) {
            my $library = Koha::Libraries->find($branch_code);
            $branch_name = $library ? $library->branchname : $branch_code;
        }

        # Store printer discovery data
        $plugin->_log_printer_discovery({
            branch_code => $branch_code,
            branch_name => $branch_name,
            register_id => $register_id,
            register_name => $register_name,
            printers => $printers,
            page_url => $page_url,
            qz_version => $body->{qz_version},
            hostname => $body->{hostname},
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

        # Only capture diagnostics when discovery or debug mode is enabled.
        # This lets an admin turn fleet-wide connection logging on centrally
        # in plugin config without touching each till.
        my $discovery_mode = $plugin->retrieve_data('discovery_mode') || 0;
        my $debug_mode = $plugin->retrieve_data('debug_mode') || 0;
        unless ($discovery_mode || $debug_mode) {
            return $c->render(
                json => {
                    status => 'ignored'
                },
                status => 200
            );
        }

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
        my $register_id    = $body->{register_id} || '';
        my $page_url       = $body->{page_url} || 'unknown_url';

        # Get branch and register information from session
        my $userenv = C4::Context->userenv;
        my $branch_code = $userenv ? $userenv->{'branch'} : 'unknown';
        my $session_register_id = $userenv ? ($userenv->{'register_id'} || '') : '';

        # Use session register_id if not provided in request
        $register_id = $session_register_id if !$register_id;

        # Get register and branch names for display
        my $register_name = '';
        my $branch_name = '';

        if ($register_id) {
            my $register = Koha::Cash::Registers->find($register_id);
            if ($register) {
                $register_name = $register->name;
                my $library = $register->library;
                $branch_name = $library ? $library->branchname : $branch_code;
            }
        }

        # If no register but we have branch code, get branch name
        if (!$branch_name && $branch_code) {
            my $library = Koha::Libraries->find($branch_code);
            $branch_name = $library ? $library->branchname : $branch_code;
        }

        # Store diagnostic failure (connection or drawer category)
        $plugin->_log_connection_failure({
            branch_code    => $branch_code,
            branch_name    => $branch_name,
            register_id    => $register_id,
            register_name  => $register_name,
            category       => $category,
            failure_type   => $failure_type,
            error_message  => $error_message,
            error_name     => $error_name,
            timeout_ms     => $timeout_ms,
            secure_context => $secure_context,
            printer        => $printer,
            user_agent     => $user_agent,
            page_url       => $page_url,
            qz_version     => $body->{qz_version},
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

        unless (length $plugin->_sanitize_hostname($hostname)) {
            return $c->render(
                json => {
                    error => 'Invalid or missing hostname',
                    error_code => 'INVALID_HOSTNAME'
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

        my $saved = $plugin->_set_pc_printer_override($hostname, $register_id, $printer);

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
                hostname    => $plugin->_sanitize_hostname($hostname),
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

1;
