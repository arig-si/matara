defmodule Matara.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  alias Ecto.Adapters.SQL.Sandbox
  alias Matara.EventStore.Subscriber

  @impl true
  def start(_type, _args) do
    children = [
      {Matara.RateLimit, [clean_period: to_timeout(minute: 1)]},
      MataraWeb.Telemetry,
      Matara.Repo,
      Matara.EventStore.Supervisor,
      Matara.Work.Partition,
      {MataraWeb.WorkItemMcp.Server, transport: {:streamable_http, start: true}},
      {MataraWeb.CustomerMcp.Server,
       transport: {:streamable_http, start: true}, session_store: false},
      {DNSCluster, query: Application.get_env(:matara, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Matara.PubSub},
      {Oban, oban_opts()}
    ]

    children = children ++ heartbeat_children() ++ subscribers() ++ [MataraWeb.Endpoint]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Matara.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @doc "Oban's options. An IEx session runs no queues and no plugins, so no cron."
  def oban_opts do
    oban_opts = Application.fetch_env!(:matara, Oban)

    if iex?() do
      oban_opts
      |> Keyword.put(:queues, false)
      |> Keyword.put(:plugins, false)
    else
      oban_opts
    end
  end

  defp heartbeat_children do
    if Matara.Repo.config()[:pool] == Sandbox,
      do: [],
      else: [Matara.Work.RunnerWatch]
  end

  defp iex?, do: Code.ensure_loaded?(IEx) and IEx.started?()

  defp subscribers?, do: Matara.Repo.config()[:pool] != Sandbox and not iex?()

  defp subscribers do
    if subscribers?() do
      [
        {Subscriber, Matara.Work.Projections.Inbox.projection()},
        {Subscriber, Matara.Work.Projections.Wanted.projection()},
        {Subscriber, Matara.Work.Projections.History.projection()},
        {Subscriber, Matara.Work.Projections.ApprovalClosing.projection()},
        {Subscriber, Matara.Work.Projections.RunnerBlockers.projection()}
      ]
    else
      []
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
