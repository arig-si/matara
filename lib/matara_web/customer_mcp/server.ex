defmodule MataraWeb.CustomerMcp.Server do
  @moduledoc false

  use Anubis.Server,
    name: "matara-customer",
    version: "0.3.0",
    capabilities: [:tools],
    protocol_versions: ~w(2025-03-26 2025-06-18 2025-11-25 2026-07-28)

  alias MataraWeb.CustomerMcp.Tools

  component Tools.ListFloors
  component Tools.CreateWorkOrder
  component Tools.GetWorkOrder
  component Tools.AmendWorkOrder
  component Tools.AddBudget
  component Tools.AcceptWorkOrder
  component Tools.RejectWorkOrder
  component Tools.CancelWorkOrder
end
