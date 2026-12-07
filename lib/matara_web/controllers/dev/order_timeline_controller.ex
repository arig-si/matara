defmodule MataraWeb.Dev.OrderTimelineController do
  use MataraWeb, :controller

  def show(conn, _params) do
    conn
    |> put_view(MataraWeb.Dev.OrderTimelineHTML)
    |> render(:show,
      page_title: "Work Order timeline",
      orders: MataraWeb.Dev.OrderTimelineFixtures.all()
    )
  end
end
