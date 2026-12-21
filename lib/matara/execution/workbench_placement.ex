defmodule Matara.Execution.WorkbenchPlacement do
  @moduledoc "Chooses the offer a Work Item's Workbench is created on."

  alias Matara.WorkbenchProviders.Offer

  def select(%{requires: requires, granted: granted}, offers, unknown, used) do
    allowed = Map.filter(offers, fn {provider_id, _offers} -> provider_id in granted end)

    result =
      if map_size(offers) > 0 and map_size(allowed) == 0,
        do: {:error, "no connected Workbench Provider is granted to the Floor"},
        else: choose(requires, allowed, used)

    case result do
      {:error, reason} when unknown != [] ->
        {:error, reason <> " (a connected Workbench Provider has not reported its offers yet)"}

      result ->
        result
    end
  end

  def choose(requires, offers, used) do
    all = for {provider_id, list} <- offers, offer <- list, do: {provider_id, offer}
    fitting = Enum.filter(all, fn {_provider_id, offer} -> fits?(offer, requires) end)

    free =
      for {provider_id, offer} <- fitting,
          left = offer.capacity - Map.get(used, {provider_id, offer.name}, 0),
          left > 0,
          do: {left, provider_id, offer}

    case Enum.sort_by(free, fn {left, provider_id, offer} ->
           {-left, to_string(provider_id), offer.name}
         end) do
      [{_left, provider_id, %Offer{name: name}} | _] -> {:ok, provider_id, name}
      [] -> {:error, reason(all, fitting, requires)}
    end
  end

  defp fits?(%Offer{labels: labels}, requires),
    do: Enum.all?(requires, fn {key, value} -> labels[key] == value end)

  defp reason([], _fitting, _requires), do: "no Workbench Provider offers a Workbench"

  defp reason(_all, [], requires), do: "no offer carries #{describe(requires)}"

  defp reason(_all, _fitting, requires),
    do: "every offer that carries #{describe(requires)} is full"

  defp describe(requires) when map_size(requires) == 0, do: "the required labels"

  defp describe(requires),
    do: requires |> Enum.sort() |> Enum.map_join(", ", fn {key, value} -> "#{key}=#{value}" end)
end
