defmodule MataraWeb.Floors.FloorsLive.Components.Cells do
  @moduledoc false
  use MataraWeb, :html

  import MataraWeb.Components.Molecules.Timestamp, only: [timestamp: 1]

  alias MataraWeb.Components.MishkaTable

  attr :row, :map, required: true
  attr :now, :any, required: true

  def cells(assigns) do
    ~H"""
    <MishkaTable.mishka_td class="align-top">
      <.link navigate={~p"/floors/#{@row.id}"} class="theme-link font-semibold wrap-anywhere">
        {@row.name}
      </.link>
    </MishkaTable.mishka_td>
    <MishkaTable.mishka_td class="align-top whitespace-nowrap text-right">
      {@row.default_revision_number}
    </MishkaTable.mishka_td>
    <MishkaTable.mishka_td class="align-top whitespace-nowrap text-right">
      {@row.revision_count}
    </MishkaTable.mishka_td>
    <MishkaTable.mishka_td class="align-top whitespace-nowrap text-right">
      {@row.station_count}
    </MishkaTable.mishka_td>
    <MishkaTable.mishka_td class="align-top whitespace-nowrap">
      {@row.open}
      <span :if={@row.needs_you > 0} class="text-sm text-(--needs-you-border)">
        · {@row.needs_you} need you
      </span>
    </MishkaTable.mishka_td>
    <MishkaTable.mishka_td class="align-top whitespace-nowrap">
      <.timestamp :if={@row.last_submitted_at} at={@row.last_submitted_at} now={@now} />
    </MishkaTable.mishka_td>
    """
  end
end
