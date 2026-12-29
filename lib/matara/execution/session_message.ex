defmodule Matara.Execution.SessionMessage do
  @moduledoc "A text that a session wrote, numbered by the version the session had then. `run` counts how often the session had started running, and a `final` one is the last before it became idle."
  use Ecto.Schema

  alias Matara.Ids

  @primary_key false
  schema "execution_session_messages" do
    field :session_id, TypeID, prefix: Ids.session_prefix(), type: :uuid, primary_key: true
    field :number, :integer, primary_key: true
    field :run, :integer
    field :final, :boolean
    field :text, :string
    field :written_at, :utc_datetime_usec
  end
end
