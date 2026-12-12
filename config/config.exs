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

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  matara: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

config :live_svelte, ssr_module: MataraWeb.Ducktory.SSR

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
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

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  matara: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

config :volt,
  root: "assets/ducktory",
  entry: "assets/ducktory/app.js",
  outdir: "priv/static/assets/ducktory",
  asset_url_prefix: "/assets/ducktory",
  sources: ["**/*.{js,ts,svelte}"],
  resolve_dirs: ["deps"],
  aliases: %{"@ducktory/components" => "assets/ducktory/components.js"},
  plugins: [MataraWeb.Ducktory.Build.LucideIcons, MataraWeb.Ducktory.Build.SvelteModules],
  target: :es2022,
  sourcemap: false,
  code_splitting: false,
  tailwind: [
    css: "assets/ducktory/app.css",
    name: "tailwind",
    sources: [
      %{base: "assets/ducktory/design-system/", pattern: "**/*.{svelte,ts}"},
      %{base: "assets/ducktory/views/", pattern: "**/*.{svelte,ts}"},
      %{base: "lib/matara_web/ducktory/", pattern: "**/*.{ex,heex}"}
    ]
  ]

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
