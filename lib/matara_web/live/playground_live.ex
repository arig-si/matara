defmodule MataraWeb.PlaygroundLive do
  @moduledoc """
  Development page for the design system and for how a Svelte page talks to LiveView.
  The data is made up.
  """

  use MataraWeb, :live_view

  alias MataraWeb.FormProps

  @tabs ["brand", "components", "views", "plumbing"]

  @work_orders [
    %{
      id: "WO-1042",
      name: "Restock pond-side snack bar",
      assignee: "Dana",
      status: "in_progress"
    },
    %{id: "WO-1043", name: "Replace reed filters, tank B", assignee: "Omri", status: "open"},
    %{id: "WO-1039", name: "Quack-proof the meeting room", assignee: "Lior", status: "done"},
    %{id: "WO-1037", name: "Order 400 rubber ducks", assignee: "Dana", status: "cancelled"}
  ]

  @items [
    %{
      id: "reeds",
      name: "Plant reeds",
      notes: "Along the **north** bank.\n\n- 40 plants\n- no lilies"
    },
    %{
      id: "signs",
      name: "Put up signs",
      notes: "Read the [brand board](https://example.com) first."
    }
  ]

  @types %{email: :string, password: :string}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Playground",
       work_orders: @work_orders,
       events: [],
       form: pond_form(%{}, nil),
       submit_now: false
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab = if params["tab"] in @tabs, do: params["tab"], else: "brand"

    {:noreply, assign(socket, tab: tab, selected: Enum.find(@items, &(&1.id == params["item"])))}
  end

  @impl true
  def handle_event("complete", %{"id" => id}, socket),
    do: {:noreply, update_status(socket, "complete", id, "done")}

  def handle_event("cancel", %{"id" => id}, socket),
    do: {:noreply, update_status(socket, "cancel", id, "cancelled")}

  def handle_event("validate_pond", %{"pond" => params}, socket),
    do: {:noreply, assign(socket, form: pond_form(params, :validate), submit_now: false)}

  def handle_event("submit_pond", %{"pond" => params}, socket) do
    form = pond_form(params, :insert)
    {:noreply, assign(socket, form: form, submit_now: form.source.valid?)}
  end

  def handle_event("flash", %{"kind" => "error"}, socket),
    do: {:noreply, put_flash(socket, :error, "The pond is closed.")}

  def handle_event("flash", _params, socket),
    do: {:noreply, put_flash(socket, :info, "Quack received.")}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.shell flash={@flash} socket={@socket}>
      <LiveSvelte.svelte
        name="Playground"
        id="playground"
        props={
          %{
            workOrders: @work_orders,
            events: @events,
            tab: @tab,
            plumbing: %{
              form: FormProps.build(@form, [:email, :password], secret: [:password]),
              submitNow: @submit_now,
              items: Enum.map(items(), &Map.take(&1, [:id, :name, :notes])),
              selected: selected(@selected)
            }
          }
        }
        socket={@socket}
      />
    </Layouts.shell>
    """
  end

  defp items, do: @items

  defp selected(nil), do: nil

  defp selected(item),
    do: %{id: item.id, name: item.name, notesHtml: MataraWeb.Markdown.to_html(item.notes)}

  defp pond_form(params, action) do
    {%{}, @types}
    |> Ecto.Changeset.cast(params, Map.keys(@types))
    |> Ecto.Changeset.validate_required(Map.keys(@types))
    |> Ecto.Changeset.validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/,
      message: "must have the @ sign and no spaces"
    )
    |> Ecto.Changeset.validate_length(:password, min: 12)
    |> to_form(as: :pond, action: action)
  end

  defp update_status(socket, event, id, status) do
    socket
    |> update(:work_orders, fn orders ->
      Enum.map(orders, fn
        %{id: ^id} = order -> %{order | status: status}
        order -> order
      end)
    end)
    |> update(:events, &["#{event} #{id}" | &1])
  end
end
