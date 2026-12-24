import Config

# Give each Mix test partition its own database in either connection mode.
partition = System.get_env("MIX_TEST_PARTITION", "")

database_config =
  case System.get_env("DATABASE_URL") do
    url when url in [nil, ""] ->
      host = System.get_env("PGHOST") || System.tmp_dir!()
      address = if String.starts_with?(host, "/"), do: [socket_dir: host], else: [hostname: host]

      address ++
        [
          port: String.to_integer(System.get_env("PGPORT", "5432")),
          username: System.get_env("PGUSER") || System.get_env("USER", "matarunner"),
          password: System.get_env("PGPASSWORD"),
          database: System.get_env("PGDATABASE", "matara_test") <> partition
        ]

    url ->
      uri = URI.parse(url)

      if partition == "" or uri.path in [nil, "/"] do
        [url: url]
      else
        [url: URI.to_string(%{uri | path: uri.path <> partition})]
      end
  end

# Only in tests, remove the complexity from the password hashing algorithm
config :bcrypt_elixir, :log_rounds, 1

config :live_svelte, ssr: false, enable_props_diff: false

# Print only warnings and errors during test
config :logger, level: :warning

config :matara, Matara.Execution,
  timings: [
    ready_after: to_timeout(second: 16),
    wake_retry: 20,
    create: to_timeout(second: 16),
    list: to_timeout(second: 16),
    prepare: to_timeout(second: 16),
    setup: to_timeout(second: 16),
    start_agent: to_timeout(second: 16),
    attach: to_timeout(second: 16),
    stop_agent: to_timeout(second: 16),
    destroy: to_timeout(second: 16),
    turn_retry: 10,
    poll: to_timeout(second: 20),
    fast_poll: 100,
    resync: to_timeout(hour: 1),
    ack: 100,
    backoff: 20
  ]

# In test we don't send emails
config :matara, Matara.Mailer, adapter: Swoosh.Adapters.Test
config :matara, Matara.Repo, database_config

config :matara, Matara.Repo,
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2,
  queue_target: 5_000,
  queue_interval: 10_000

config :matara, Matara.WorkbenchProviders, offers_retry: 100

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :matara, MataraWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "AyIZ+vbUXdW7Q5I4Zj4nZZ+zxUYTIvfh8wT0vMaW2Cl9srnJkI6n8eYSu3i5BIhT",
  server: false

# Oban runs no jobs on its own in tests.
config :matara, Oban, testing: :manual
config :matara, :email_enabled, true
config :matara, :sql_sandbox, true
config :matara, dev_routes: true
config :matara, secrets_key: "test-only-matara-secrets-key-0123456789abcdef"
config :matara, wake_scope_refresh_ms: 50
config :matara, workbench_provider_idle_timeout_ms: 2_000
config :matara, workbench_provider_initialize_timeout_ms: 1_000

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false
