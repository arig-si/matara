import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/matara start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :matara, MataraWeb.Endpoint, server: true
end

port = String.to_integer(System.get_env("PORT", "4000"))
config :matara, MataraWeb.Endpoint, http: [port: port]

case System.get_env("MATARA_RUNNER_URL", "") |> String.trim() |> String.trim_trailing("/") do
  "" -> :ok
  url -> config :matara, :runner_url, url
end

runner_silent_after =
  case Integer.parse(System.get_env("MATARA_RUNNER_SILENT_AFTER", "60")) do
    {seconds, ""} when seconds >= 1 -> seconds
    _ -> raise "MATARA_RUNNER_SILENT_AFTER must be a whole number of seconds, at least 1"
  end

config :matara, :runner_silent_after_ms, runner_silent_after * 1_000

if endpoint = System.get_env("MATARA_STORAGE_ENDPOINT") do
  config :matara,
         :file_storage,
         {Matara.Files.Storage.S3,
          [
            endpoint: endpoint,
            region: System.get_env("MATARA_STORAGE_REGION", "us-east-1"),
            bucket: System.fetch_env!("MATARA_STORAGE_BUCKET"),
            access_key_id: System.fetch_env!("MATARA_STORAGE_ACCESS_KEY_ID"),
            secret_access_key: System.fetch_env!("MATARA_STORAGE_SECRET_ACCESS_KEY")
          ]}
end

if url = System.get_env("WALGIT_URL") do
  token = System.get_env("WALGIT_TOKEN") || File.read!(System.fetch_env!("WALGIT_TOKEN_FILE"))
  token = String.trim(token)

  if token == "" or String.contains?(token, ["\r", "\n"]) do
    raise "WALGIT_TOKEN or WALGIT_TOKEN_FILE must provide a bearer token"
  end

  config :matara, Matara.Work.GitStorage, Matara.Work.GitStorage.Walgit
  config :matara, Matara.Work.GitStorage.Walgit, url: String.trim_trailing(url, "/"), token: token
  config :matara, Matara.Repositories.GitStorage, Matara.Repositories.GitStorage.Walgit

  config :matara, Matara.Repositories.GitStorage.Walgit,
    url: String.trim_trailing(url, "/"),
    token: token
end

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :matara, MataraWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Gettext translations
        ~r"priv/gettext/.*\.po$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/matara_web/router\.ex$"E,
        ~r"lib/matara_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :matara, Matara.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  secrets_key =
    case System.get_env("MATARA_SECRETS_KEY") do
      key when is_binary(key) and byte_size(key) >= 32 ->
        key

      nil ->
        raise """
        environment variable MATARA_SECRETS_KEY is missing.
        It encrypts Floor secrets and must be at least 32 characters.
        You can generate one by calling: mix phx.gen.secret
        """

      _short ->
        raise """
        environment variable MATARA_SECRETS_KEY is too short.
        It encrypts Floor secrets and must be at least 32 characters.
        You can generate one by calling: mix phx.gen.secret
        """
    end

  config :matara,
    secrets_key: secrets_key,
    secrets_key_previous:
      System.get_env("MATARA_SECRETS_KEY_PREVIOUS", "")
      |> String.trim()
      |> then(&if(&1 == "", do: nil, else: &1))

  host = System.get_env("PHX_HOST", "example.com")

  scheme =
    case System.get_env("PHX_SCHEME", "https") do
      scheme when scheme in ["http", "https"] -> scheme
      _ -> raise "PHX_SCHEME must be http or https"
    end

  public_port =
    case System.get_env("PHX_PUBLIC_PORT") do
      value when value in [nil, ""] -> if scheme == "https", do: 443, else: port
      value -> String.to_integer(value)
    end

  check_origin =
    if host in ["localhost", "127.0.0.1"] do
      ["#{scheme}://localhost:#{public_port}", "#{scheme}://127.0.0.1:#{public_port}"]
    else
      true
    end

  config :matara, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :matara, MataraWeb.Endpoint,
    url: [host: host, port: public_port, scheme: scheme],
    check_origin: check_origin,
    http: [ip: {0, 0, 0, 0}],
    secret_key_base: secret_key_base

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Here is an example configuration for Mailgun:
  #
  #     config :matara, Matara.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # Most non-SMTP adapters require an API client. Swoosh supports Req, Hackney,
  # and Finch out-of-the-box. This configuration is typically done at
  # compile-time in your config/prod.exs:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Req
  #
  # See https://swoosh.hexdocs.pm/Swoosh.html#module-installation for details.
end
