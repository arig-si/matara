defmodule Matara.Work.Evented.ApprovalClaim do
  @moduledoc false
  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key {:work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid}
  schema "work_item_approval_claims" do
    field :runner_session_id, Ecto.UUID
    field :run, :integer
    field :token_id, Ecto.UUID
    field :epoch, :integer
    field :claimed_at, :utc_datetime_usec
  end
end
