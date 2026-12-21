defmodule MataraWeb.Floors.FloorLive.Data.Contents do
  @moduledoc false

  def build(contents) do
    %{revision: revision, stations: stations, groups: groups} = contents
    by_group = Enum.group_by(stations, & &1.group_id)
    by_parent = Enum.group_by(groups, & &1.parent_group_id)
    tree = tree(nil, by_parent, by_group)

    %{
      settings: %{
        number: revision.number,
        frozen?: revision.frozen,
        handoff_rounds: revision.handoff_rounds,
        runtime: flatten(revision.runtime),
        load_on_start: revision.load_on_start
      },
      shape: if(stations != [], do: sketch(hd(tree))),
      skills: contents.skills,
      secrets: contents.secret_references,
      extensions: contents.extension_references
    }
  end

  defp tree(parent_id, by_parent, by_group) do
    for group <- Map.get(by_parent, parent_id, []) do
      %{
        id: group.id,
        name: group.name,
        stations: for(station <- Map.get(by_group, group.id, []), do: station(station, group)),
        children: tree(group.id, by_parent, by_group)
      }
    end
  end

  def selected_station(%{stations: stations, groups: groups}, id) do
    with %{} = station <- Enum.find(stations, &(&1.id == id)) do
      group = Enum.find(groups, &(&1.id == station.group_id))
      station |> station(group) |> Map.put(:group, group.name)
    end
  end

  defp sketch(group) do
    root = Enum.find(group.stations, & &1.root?)
    stations = for station <- group.stations, not station.root?, do: {:station, station}
    {rooted, rootless} = group.children |> Enum.map(&sketch/1) |> Enum.split_with(& &1.root)

    {sends, loose} =
      if root,
        do: {stations ++ boxes(rooted), boxes(rootless)},
        else: {[], stations ++ boxes(rooted ++ rootless)}

    %{id: group.id, name: group.name, root: root, sends: sends, loose: loose}
  end

  defp boxes(sketches), do: Enum.map(sketches, &{:group, &1})

  defp station(station, group) do
    %{
      id: station.id,
      name: station.name,
      title: station.title,
      job: station.job,
      root?: station.id == group.root_station_id,
      profiles: station.profiles,
      worker: station.worker,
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
