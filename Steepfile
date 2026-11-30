# frozen_string_literal: true

D = Steep::Diagnostic

target :lib do
  signature "sig", "sig-shims"
  check "lib"
  library "digest", "json", "net-http", "uri", "openssl"

  configure_code_diagnostics(D::Ruby.strict)
end
