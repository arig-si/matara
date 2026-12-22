defmodule Matara.Execution.RetransmissionBuffer.Message do
  @moduledoc "An `agent/message` Matara sent and the provider has not confirmed yet."
  use Ecto.Schema

  alias Matara.Ids

  @primary_key false
  schema "execution_retransmission_buffer" do
    field :workbench_id, TypeID,
      prefix: Ids.workbench_prefix(),
      type: :uuid,
      primary_key: true

    field :seq, :integer, primary_key: true
    field :line, :string
  end
end
