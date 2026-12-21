defmodule Matara.Execution.Telemetry do
  @moduledoc "The events an Execution tree emits at `[:matara, :execution, source, event]`. Every event carries the tree's name as `:tree`, so a test can wait for what happened in its own tree."

  def worker(data, event, meta \\ %{}) do
    execute(
      data.options,
      :worker,
      event,
      Map.merge(meta, %{work_item_id: data.work_item_id, pid: self()})
    )
  end

  def dispatcher(options, event, meta \\ %{}), do: execute(options, :dispatcher, event, meta)

  defp execute(options, source, event, meta),
    do:
      :telemetry.execute(
        [:matara, :execution, source, event],
        %{},
        Map.put(meta, :tree, options.supervisor)
      )
end
