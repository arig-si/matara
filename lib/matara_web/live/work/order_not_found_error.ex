defmodule MataraWeb.Work.OrderNotFoundError do
  @moduledoc false
  defexception message: "Work Order unavailable", plug_status: 404
end
