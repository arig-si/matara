defmodule Matara.Extensions.Health do
  @moduledoc "What is wrong with the registered Extensions, and the order the connected ones depend in."

  @hooks ["workbench/prepare"]
  @events ["workbench/destroyed"]
  @unread "The registered Extensions could not be read"

  def unread, do: @unread

  def unavailable?(faults, identifier), do: unavailable(identifier) in faults

  def faults(statuses, disabled \\ []) do
    identifiers = statuses |> Map.keys() |> Enum.sort()

    Enum.flat_map(identifiers, &own_faults(&1, statuses[&1], statuses, disabled)) ++
      cycles(identifiers, statuses)
  end

  def connected(statuses) do
    up =
      for {identifier, {:up, announced}} <- statuses,
          into: %{},
          do: {identifier, describe(announced, identifier)}

    order(up, up |> Map.keys() |> Enum.sort(), [])
  end

  defp describe(announced, identifier) do
    announced
    |> Map.put(:identifier, identifier)
    |> Map.put(:title, announced[:title] || identifier)
  end

  defp own_faults(identifier, {:up, announced}, statuses, disabled) do
    unknown(identifier, "Extension Hook", Enum.reject(announced.hooks, &(&1 in @hooks))) ++
      unknown(identifier, "Extension Event", Enum.reject(announced.events, &(&1 in @events))) ++
      for dependency <- Enum.uniq(announced.depends_on),
          not is_map_key(statuses, dependency) do
        why = if dependency in disabled, do: "disabled", else: "not registered"
        {identifier, "Extension #{identifier} depends on #{dependency}, which is #{why}"}
      end
  end

  defp own_faults(identifier, _not_up, _statuses, _disabled),
    do: [{identifier, unavailable(identifier)}]

  defp unavailable(identifier), do: "Extension #{identifier} is unavailable"

  defp unknown(identifier, kind, names) do
    for name <- Enum.uniq(names) do
      {identifier, "Extension #{identifier} asks for an unknown #{kind}: #{name}"}
    end
  end

  defp cycles(identifiers, statuses) do
    {faults, _seen} =
      Enum.reduce(identifiers, {[], MapSet.new()}, fn identifier, {faults, seen} ->
        with false <- MapSet.member?(seen, identifier),
             [_ | _] = cycle <- path_back(identifier, statuses, [[identifier]], MapSet.new()) do
          text = "Dependency cycle: " <> Enum.join(cycle ++ [identifier], " -> ")
          {[{identifier, text} | faults], Enum.into(cycle, seen)}
        else
          _none -> {faults, seen}
        end
      end)

    Enum.reverse(faults)
  end

  defp path_back(_start, _statuses, [], _visited), do: nil

  defp path_back(start, statuses, [[last | _] = path | paths], visited) do
    dependencies = dependencies(statuses[last])

    if start in dependencies do
      Enum.reverse(path)
    else
      next = dependencies |> Enum.reject(&MapSet.member?(visited, &1)) |> Enum.sort()

      path_back(
        start,
        statuses,
        paths ++ Enum.map(next, &[&1 | path]),
        Enum.into(next, visited)
      )
    end
  end

  defp dependencies({:up, announced}), do: announced.depends_on
  defp dependencies(_not_up), do: []

  defp order(_up, [], ordered), do: Enum.reverse(ordered)

  defp order(up, waiting, ordered) do
    next =
      Enum.find(waiting, hd(waiting), fn identifier ->
        not Enum.any?(up[identifier].depends_on, &(&1 in waiting))
      end)

    order(up, List.delete(waiting, next), [up[next] | ordered])
  end
end
