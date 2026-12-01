import Config

# The library reads its settings from the host app's config
# (docs/host.md). This file only configures the library's own tests.
if config_env() == :test, do: import_config("test.exs")
