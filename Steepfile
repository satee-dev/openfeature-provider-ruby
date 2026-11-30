require "yaml"

target :lib do
  signature "sig", "steep"
  check "lib"

  library "openfeature-sdk", "json", "digest", *YAML.load_file("sig/manifest.yaml")["dependencies"].map { it["name"] }

  configure_code_diagnostics(Steep::Diagnostic::Ruby.default)
end
