defmodule MataraWeb.OrderNotFoundError do
  defexception message: "Work Order unavailable", plug_status: 404
end
