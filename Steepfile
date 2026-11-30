# frozen_string_literal: true

D = Steep::Diagnostic

target :lib do
  signature "sig", "sig-shims"
  check "lib"
  library "digest", "json", "net-http", "uri", "openssl", "time"

  configure_code_diagnostics(D::Ruby.strict)
end
