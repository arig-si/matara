defmodule Matara.Execution.Telemetry do
  @moduledoc "The events Execution emits to observe a running system, at `[:matara, :execution | path]`. Each carries `session_id`, `workbench_id` and `provider_id` where they exist."

  @ids [:session_id, :workbench_id, :provider_id]

  def emit(ids, path, measurements \\ %{}, meta \\ %{}),
    do: :telemetry.execute([:matara, :execution | path], measurements, Map.merge(take(ids), meta))

  def span(ids, path, fun) do
    :telemetry.span([:matara, :execution | path], take(ids), fn ->
      {result, meta} = fun.()
      {result, Map.merge(take(ids), meta)}
    end)
  end

  def since(started), do: System.monotonic_time() - started

  def since_recorded(%DateTime{} = recorded_at) do
    DateTime.utc_now()
    |> DateTime.diff(recorded_at, :microsecond)
    |> System.convert_time_unit(:microsecond, :native)
  end

  def since_recorded(nil), do: 0

  defp take(%{session: session} = ids),
    do: ids |> Map.delete(:session) |> Map.put(:session_id, session.id) |> take()

  defp take(ids) do
    ids |> Map.take(@ids) |> Map.new(fn {key, value} -> {key, to_string(value)} end)
  end
end
