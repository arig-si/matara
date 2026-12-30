defmodule MataraWeb.ExtensionAPI.Errors do
  @moduledoc false

  alias Matara.ValidationErrors

  def invalid_params, do: {:error, -32_602, "Invalid params"}

  def invalid_params(changeset),
    do:
      {:error, -32_602, "Invalid params", %{errors: ValidationErrors.traverse_errors(changeset)}}

  def reply(:unknown_timer), do: {:error, -32_013, "Unknown timer"}
  def reply(:unknown_work_item), do: {:error, -32_014, "Unknown Work Item"}
  def reply(:unknown_workbench), do: {:error, -32_004, "Unknown Workbench"}
  def reply(:unavailable), do: {:error, -32_012, "Workbench unavailable"}
  def reply(:command_timed_out), do: {:error, -32_007, "Command timed out"}
  def reply(:invalid_request), do: invalid_params()
  def reply(:no_object_storage), do: reply({:transfer_failed, "Matara has no object storage"})
  def reply({:transfer_failed, reason}), do: {:error, -32_008, "Transfer failed", reason}
  def reply(_reason), do: {:error, -32_603, "Internal error"}
end
