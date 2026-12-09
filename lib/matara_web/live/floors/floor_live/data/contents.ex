defmodule MataraWeb.Floors.FloorLive.Data.Contents do
  @moduledoc false

  def build(contents) do
    %{revision: revision, stations: stations, groups: groups} = contents
    by_group = Enum.group_by(stations, & &1.group_id)
    by_parent = Enum.group_by(groups, & &1.parent_group_id)
    names = Map.new(stations, &{&1.id, &1.name})

    %{
      settings: %{
        number: revision.number,
        frozen?: revision.frozen,
        handoff_rounds: revision.handoff_rounds,
        runtime: flatten(revision.runtime),
        load_on_start: revision.load_on_start
      },
      groups: tree(nil, by_parent, by_group, names),
      station_count: length(stations),
      skills: contents.skills,
      secrets: contents.secret_references,
      extensions: contents.extension_references
    }
  end

  defp tree(parent_id, by_parent, by_group, names) do
    for group <- Map.get(by_parent, parent_id, []) do
      %{
        id: group.id,
        name: group.name,
        root: names[group.root_station_id],
        stations: for(station <- Map.get(by_group, group.id, []), do: station(station, group)),
        children: tree(group.id, by_parent, by_group, names)
      }
    end
  end

  defp station(station, group) do
    %{
      id: station.id,
      name: station.name,
      title: station.title,
      job: station.job,
      root?: station.id == group.root_station_id,
      profiles: station.profiles,
      skills: station.skills
    }
  end

  defp flatten(map, prefix \\ nil) do
    map
    |> Enum.sort()
    |> Enum.flat_map(fn
      {key, %{} = nested} when nested != %{} -> flatten(nested, join(prefix, key))
      {key, value} -> [{join(prefix, key), show(value)}]
    end)
  end

  defp join(nil, key), do: key
  defp join(prefix, key), do: "#{prefix}.#{key}"

  defp show(value) when is_binary(value), do: value
  defp show(value) when is_number(value) or is_boolean(value), do: to_string(value)
  defp show(value), do: Jason.encode!(value)
end
