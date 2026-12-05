defmodule MataraWeb.CustomerMcp.Trouble do
  @moduledoc false

  import Ecto.Query

  alias Matara.Page
  alias Matara.Work.{Access, Item}

  def page(scope, order_id, page) do
    query =
      from item in Access.items(scope),
        where: item.order_id == ^order_id and item.state not in ^Item.final_states(),
        where:
          not is_nil(item.held_kind) or
            fragment("?->>'value'", item.actual) in ["crashed", "waiting"] or
            fragment("jsonb_typeof(?) = 'object'", item.not_responding),
        select: %{
          id: item.id,
          station_id: item.station_id,
          title: item.title,
          state: item.state,
          held_kind: item.held_kind,
          held_detail: item.held_detail,
          wanted_reason: fragment("?->>'reason'", item.wanted),
          wanted_detail: fragment("?->>'detail'", item.wanted),
          wanted_since: fragment("?->>'since'", item.wanted),
          actual:
            fragment(
              """
              jsonb_build_object(
                'value', ?->'value',
                'crashes', ?->'crashes',
                'waiting_for', ?->'waiting_for',
                'reason', ?->'reason',
                'since', ?->'since',
                'run', ?->'run'
              )
              """,
              item.actual,
              item.actual,
              item.actual,
              item.actual,
              item.actual,
              item.actual
            ),
          silence:
            fragment(
              """
              CASE WHEN jsonb_typeof(?) = 'object' THEN
                jsonb_build_object('heard_at', ?->'heard_at', 'since', ?->'since', 'run', ?->'run')
              END
              """,
              item.not_responding,
              item.not_responding,
              item.not_responding,
              item.not_responding
            )
        }

    Page.paginate(query, :id, page, fn item ->
      %{
        work_item_id: item.id,
        station_id: item.station_id,
        title: item.title,
        state: item.state,
        findings: Enum.reject([hold(item), actual(item.actual), silence(item.silence)], &is_nil/1)
      }
    end)
  end

  defp hold(%{held_kind: nil}), do: nil

  defp hold(item) do
    same_hold? = item.wanted_reason == "held_" <> item.held_kind

    %{
      kind: "hold",
      held_kind: item.held_kind,
      held_detail: item.held_detail || if(same_hold?, do: item.wanted_detail),
      since: if(same_hold?, do: item.wanted_since)
    }
  end

  defp actual(%{"value" => "crashed"} = actual),
    do: actual |> Map.take(~w(crashes reason since run)) |> Map.put("kind", "crashed")

  defp actual(%{"value" => "waiting"} = actual),
    do: actual |> Map.take(~w(waiting_for reason since run)) |> Map.put("kind", "waiting")

  defp actual(_), do: nil

  defp silence(nil), do: nil
  defp silence(finding), do: Map.put(finding, "kind", "not_responding")
end
