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

# In test we don't send emails
config :matara, Matara.Mailer, adapter: Swoosh.Adapters.Test
config :matara, Matara.Repo, database_config

config :matara, Matara.Repo,
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2,
  queue_target: 5_000,
  queue_interval: 10_000

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :matara, MataraWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "AyIZ+vbUXdW7Q5I4Zj4nZZ+zxUYTIvfh8wT0vMaW2Cl9srnJkI6n8eYSu3i5BIhT",
  server: false

# Oban runs no jobs on its own in tests.
config :matara, Oban, testing: :manual
config :matara, :email_enabled, true
config :matara, :execution_acp_timeout_ms, 2_000
config :matara, :execution_attach_ms, to_timeout(second: 16)
config :matara, :execution_backoff_ms, 20
config :matara, :execution_create_ms, to_timeout(second: 16)
config :matara, :execution_destroy_ms, to_timeout(second: 16)
config :matara, :execution_fast_poll_ms, 100
config :matara, :execution_list_ms, to_timeout(second: 16)
config :matara, :execution_poll_ms, to_timeout(second: 20)
config :matara, :execution_start_agent_ms, to_timeout(second: 16)
config :matara, :execution_stop_agent_ms, to_timeout(second: 16)
config :matara, :execution_sweep_ms, to_timeout(hour: 1)
config :matara, :execution_turn_retry_ms, 10
config :matara, :execution_wake_retry_ms, 20
config :matara, :execution_workbench_ready_after_ms, 300
config :matara, :sql_sandbox, true
config :matara, dev_routes: true
config :matara, secrets_key: "test-only-matara-secrets-key-0123456789abcdef"
config :matara, wake_scope_refresh_ms: 50
config :matara, workbench_provider_idle_timeout_ms: 2_000
config :matara, workbench_provider_initialize_timeout_ms: 1_000
config :matara, workbench_provider_offers_retry_ms: 100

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
