defmodule Matara.Work.Views.WorkItemRunner do
  @moduledoc """
  What the runner of a Work Item, and the runtime that runs it, last reported
  about it. It is written by the reports themselves, not by the events of the
  Work Order.

  `run` is the Run of the Work Item the runtime last reported in `actual`. A
  report of an earlier Run is refused.
  """
  use Ecto.Schema

  alias Matara.Encryption
  alias Matara.Work.Ids

  @setup_output_salt "work item setup output"

  @primary_key {:id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid}
  schema "work_item_runners" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :run, :integer, default: 0
    field :heard, :map
    field :direct_heartbeat, :boolean, default: false
    field :parked, :map
    field :actual, :map
    field :session, :map
    field :setup_output_ciphertext, :string, redact: true
  end

  def parked_since(%__MODULE__{parked: %{"run" => run, "since" => since}, run: run}), do: since
  def parked_since(_runner), do: nil

  def setup_output(%__MODULE__{setup_output_ciphertext: nil}), do: nil

  def setup_output(%__MODULE__{setup_output_ciphertext: ciphertext}) do
    case Encryption.decrypt(ciphertext, @setup_output_salt) do
      {:ok, output} -> output
      :error -> nil
    end
  end

  def encrypt_setup_output(nil), do: nil
  def encrypt_setup_output(output), do: Encryption.encrypt(output, @setup_output_salt)
end
