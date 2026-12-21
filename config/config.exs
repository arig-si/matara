# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

# Anubis event details include native session IDs and raw protocol payloads.
config :anubis_mcp, :log, false

config :bodyguard, default_error: :forbidden

config :live_svelte, ssr_module: MataraWeb.Volt.SSR

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
config :matara, Matara.Mailer, adapter: Swoosh.Adapters.Local

config :matara, Matara.Repo,
  migration_primary_key: [type: :binary_id, default: {:fragment, "uuidv7()"}],
  migration_foreign_key: [type: :binary_id]

# Configure the endpoint
config :matara, MataraWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: MataraWeb.ErrorHTML, json: MataraWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Matara.PubSub,
  live_view: [signing_salt: "6wHf4yYR"]

# Background jobs, kept in the Matara database.
config :matara, Oban,
  engine: Oban.Engines.Basic,
  notifier: Oban.Notifiers.Postgres,
  repo: Matara.Repo,
  queues: [default: 10],
  plugins: [
    {Oban.Plugins.Cron, crontab: [{"*/10 * * * *", Matara.CrossContext.ScheduleFloorHardDeletes}]}
  ]

config :matara, :execution_acp_timeout_ms, to_timeout(minute: 1)
config :matara, :execution_attach_ms, to_timeout(second: 30)
config :matara, :execution_backoff_ms, to_timeout(second: 1)
config :matara, :execution_create_ms, to_timeout(second: 30)
config :matara, :execution_destroy_ms, to_timeout(minute: 2)
config :matara, :execution_fast_poll_ms, to_timeout(second: 1)
config :matara, :execution_list_ms, to_timeout(second: 30)
config :matara, :execution_poll_ms, to_timeout(second: 30)
config :matara, :execution_start_agent_ms, to_timeout(minute: 5)
config :matara, :execution_stop_agent_ms, to_timeout(minute: 2)
config :matara, :execution_sweep_ms, to_timeout(second: 30)
config :matara, :execution_tools, MataraWeb.WorkItemMcp.Tools
config :matara, :execution_turn_retry_ms, to_timeout(second: 2)
config :matara, :execution_wake_retry_ms, 250
config :matara, :execution_workbench_ready_after_ms, to_timeout(minute: 5)

config :matara, :scopes,
  user: [
    default: true,
    module: Matara.Access.Scope,
    assign_key: :current_scope,
    access_path: [:user, :id],
    schema_key: :user_id,
    schema_type: :binary_id,
    schema_table: :users,
    test_data_fixture: Matara.AccountsFixtures,
    test_setup_helper: :register_and_log_in_user
  ]

config :matara,
  ecto_repos: [Matara.Repo],
  generators: [binary_id: true, timestamp_type: :utc_datetime]

config :phoenix, :filter_parameters, ["password", "token", "setup", "setup_output"]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

config :volt,
  root: "assets/ducktory",
  entry: "assets/ducktory/app.js",
  outdir: "priv/static/assets/ducktory",
  asset_url_prefix: "/assets/ducktory",
  sources: ["**/*.{js,ts,svelte}"],
  resolve_dirs: ["deps"],
  aliases: %{"@ducktory/components" => "assets/ducktory/components.js"},
  plugins: [MataraWeb.Volt.Build.LucideIcons, MataraWeb.Volt.Build.SvelteModules],
  target: :es2022,
  sourcemap: false,
  code_splitting: false,
  tailwind: [
    css: "assets/ducktory/app.css",
    name: "tailwind",
    sources: [
      %{base: "assets/ducktory/design-system/", pattern: "**/*.{svelte,ts}"},
      %{base: "assets/ducktory/views/", pattern: "**/*.{svelte,ts}"},
      %{base: "lib/matara_web/", pattern: "**/*.{ex,heex}"}
    ]
  ]

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
