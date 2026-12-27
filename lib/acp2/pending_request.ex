defmodule ACP2.PendingRequest do
  @moduledoc false
  use Ecto.Schema

  @primary_key false
  embedded_schema do
    field :id, :integer

    field :method, Ecto.Enum,
      values: [:initialize, :new_session, :resume_session, :set_config_option, :prompt]

    field :config_id, :string
  end
end
