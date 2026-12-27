defmodule Matara.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  alias Matara.Environment
  alias Matara.Execution.ExtensionRequests

  @impl true
  def start(_type, _args) do
    children = [
      {Matara.RateLimit, [clean_period: to_timeout(minute: 1)]},
      MataraWeb.Telemetry,
      Matara.Repo,
      Matara.EventStore,
      {MataraWeb.CustomerMcp.Server,
       transport: {:streamable_http, start: true}, session_store: false},
      {DNSCluster, query: Application.get_env(:matara, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Matara.PubSub},
      Matara.WorkbenchProviders.Presence,
      {Oban, oban_opts()},
      Matara.Work.Supervisor
    ]

    children =
      children ++
        extensions() ++
        [
          {Matara.Execution.Supervisor, execution_options()},
          MataraWeb.Volt.SSR,
          MataraWeb.Endpoint
        ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Matara.Supervisor]
    Supervisor.start_link(children, opts)
  end

  defp extensions do
    handlers = %{
      "workbench/exec" => ExtensionRequests,
      "file/read" => ExtensionRequests,
      "file/upload" => ExtensionRequests,
      "file/write" => ExtensionRequests,
      "workItem/get" => ExtensionRequests
    }

    if Environment.sandbox?(), do: [], else: [{Matara.Extensions.Supervisor, handlers: handlers}]
  end

  defp execution_options do
    quiet? = Environment.sandbox?() or Environment.iex?()

    Matara.Execution.TreeConfig.default(
      dispatcher?: not Environment.sandbox?(),
      wakeups?: not quiet?
    )
  end

  @doc "Oban's options. An IEx session runs no queues and no plugins, so no cron."
  def oban_opts do
    oban_opts = Application.fetch_env!(:matara, Oban)

    if Environment.iex?() do
      oban_opts
      |> Keyword.put(:queues, false)
      |> Keyword.put(:plugins, false)
    else
      oban_opts
    end
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    MataraWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
