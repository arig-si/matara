defmodule Matara.Access.Workers.DeleteRevokedTokens do
  @moduledoc false
  use Oban.Worker, queue: :default

  import Ecto.Query

  alias Matara.Access
  alias Matara.Repo

  @keep_days 30

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    cutoff = DateTime.shift(DateTime.utc_now(), day: -@keep_days)

    Repo.delete_all(
      from token in Access.revoked_access_tokens(Access.system_scope()),
        where: token.revoked_at <= ^cutoff
    )

    :ok
  end
end
