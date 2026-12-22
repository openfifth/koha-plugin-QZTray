# Optional: needed only for certificate upload and signing, so the plugin runs
# without them. CI installs them (and libssl-dev, to build them) to test that.
recommends 'Crypt::OpenSSL::RSA';
recommends 'Crypt::OpenSSL::X509';
