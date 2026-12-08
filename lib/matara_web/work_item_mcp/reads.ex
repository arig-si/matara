defmodule MataraWeb.WorkItemMcp.Reads do
  @moduledoc false

  alias Matara.Money
  alias Matara.Work.Evented
  alias MataraWeb.WorkJson
  alias MataraWeb.Endpoint

  def call("work_item", scope, _args) do
    with {:ok, item} <- Evented.get_runner_view(scope, scope.subject_id) do
      profile = if item.profile, do: item.profile.name, else: "none"
      kind = String.replace(item.kind, "_", " ")

      {:ok,
       "Work Item #{item.work_item_id} (#{kind}): #{item.title}\n" <>
         "Work Order #{item.work_order_id}\n" <>
         "You are #{item.station.name}, its supplier. Customer: #{customer(item)}.\n" <>
         "State: #{item.state} (attempt #{item.attempt})\n" <>
         "#{budget(item)}\n" <>
         "Profile: #{profile}\n\nRequest:\n#{item.request}" <>
         section("Acceptance", item.acceptance) <>
         "\n\nHandoff: #{item.push_back_round} of #{item.handoff_rounds} rounds of push back used." <>
         attachments(item) <>
         section("Your commitment", item.commitment) <>
         section("Result you returned", item.result)}
    end
  end

  def call("work_order", scope, _args) do
    with {:ok, item} <- Evented.get_work_item(scope, scope.subject_id),
         {:ok, work_order} <- Evented.get_work_order(scope, item.work_order_id) do
      order = WorkJson.work_order_detail({work_order, false})

      {:ok,
       "Work Order #{order.id}: #{order.title}\nState: #{order.state}\n#{budget(order)}" <>
         "\n\nRequest:\n#{order.request}" <> section("Acceptance", order.acceptance)}
    end
  end

  def call("stations", scope, _args) do
    with {:ok, view} <- Evented.get_runner_view(scope, scope.subject_id) do
      prefix = "You (#{view.station.name}) send to"

      case view.stations do
        [] -> {:ok, prefix <> " no Stations."}
        stations -> {:ok, prefix <> ":" <> Enum.map_join(stations, "", &station/1)}
      end
    end
  end

  def call("inbox", scope, _args) do
    with {:ok, %{text: text}} <- Evented.read_inbox(scope, scope.subject_id),
         do: {:ok, text}
  end

  defp budget(item),
    do: "Budget: #{Money.format(item.budget_nano)}, spent: #{Money.format(item.spent_nano)}"

  defp section(_label, value) when value in [nil, ""], do: ""
  defp section(label, value), do: "\n\n#{label}:\n#{value}"

  defp customer(%{kind: "work_order", customer_id: id}) when is_binary(id),
    do: "User #{id} (the Work Order's customer)"

  defp customer(%{kind: "work_order", submitted_by: %{kind: "person", id: id}})
       when is_binary(id),
       do: "User #{id} (who submitted the Work Order)"

  defp customer(%{kind: "work_order"}), do: "the Work Order's submitter"

  defp customer(%{customer_station_name: name}) when is_binary(name), do: "the Station #{name}"
  defp customer(_item), do: "unknown"

  defp attachments(%{attachments: []}), do: ""

  defp attachments(%{attachments: attachments, work_item_id: id}) do
    "\n\nAttachments (inputs):" <> Enum.map_join(attachments, "", &attachment(&1, id))
  end

  defp attachment(%{label: label, file: file}, id) do
    url =
      Endpoint.runner_url() <> Endpoint.path("/rest/v1/items/#{id}/attachments/#{file.sha256}")

    "\n- #{label} (#{file.size} bytes, File SHA-256 #{file.sha256}): #{url}"
  end

  defp attachment(%{label: label, url: url}, _id), do: "\n- #{label}: #{url}"

  defp station(station) do
    "\n- #{station.name} \"#{station.title}\": #{station.job}\n  Now working: #{station.load}" <>
      "\n  Profiles:" <> profiles(station.profiles)
  end

  defp profiles([]), do: " none"

  defp profiles(profiles) do
    Enum.map_join(profiles, "", fn profile ->
      recommended = if profile.recommended, do: " (recommended)", else: ""

      "\n    * #{profile.name}#{recommended}: harness #{profile.harness}, model #{profile.model}, effort #{profile.effort}" <>
        "\n      when: #{profile.when}\n      cost: #{profile.cost_hint}"
    end)
  end
end
