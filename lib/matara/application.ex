defmodule Matara.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      {Matara.RateLimit, [clean_period: :timer.minutes(1)]},
      MataraWeb.Telemetry,
      Matara.Repo,
      Matara.EventStore.Supervisor,
      Matara.Work.Evented.Partition,
      {MataraWeb.WorkItemMcp.Server, transport: {:streamable_http, start: true}},
      {MataraWeb.CustomerMcp.Server,
       transport: {:streamable_http, start: true}, session_store: false},
      {DNSCluster, query: Application.get_env(:matara, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Matara.PubSub},
      {Oban, oban_opts()}
    ]

    children = children ++ heartbeat_children() ++ projections() ++ [MataraWeb.Endpoint]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Matara.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @doc "Oban's options. An IEx session runs no queues and no plugins, so no cron."
  def oban_opts do
    oban_opts = Application.fetch_env!(:matara, Oban)

    if Code.ensure_loaded?(IEx) and IEx.started?() do
      oban_opts
      |> Keyword.put(:queues, false)
      |> Keyword.put(:plugins, false)
    else
      oban_opts
    end
  end

  defp heartbeat_children do
    if Matara.Repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox,
      do: [],
      else: [Matara.Work.HeartbeatClock, Matara.Work.Evented.RunnerWatch]
  end

  defp projections do
    if Matara.Repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox,
      do: [],
      else: [
        {Matara.EventStore.Projection, Matara.Work.Evented.InboxProjection.projection()},
        {Matara.EventStore.Projection, Matara.Work.Evented.WantedProjection.projection()},
        {Matara.EventStore.Projection, Matara.Work.Evented.HistoryProjection.projection()},
        {Matara.EventStore.Projection, Matara.Work.Evented.ApprovalClosingProjection.projection()}
      ]
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    MataraWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
