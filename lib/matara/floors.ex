defmodule Matara.Floors do
  @moduledoc """
  Floor and Revision configuration, including the snapshot used for Work Orders.
  """

  @behaviour Bodyguard.Policy

  alias Matara.Floors.Queries
  alias Matara.Floors.UseCases

  defdelegate authorize(action, scope, params), to: Matara.Floors.Policy

  defdelegate subscribe, to: Queries.Floors
  defdelegate floors_including_deleted, to: Queries.Floors
  defdelegate floor_exists?(id), to: Queries.Floors
  defdelegate floor_names(ids), to: Queries.Floors
  defdelegate lock_floor(id, mode), to: Queries.Floors

  defdelegate file_exists?(floor_id, sha256), to: Queries.Files
  defdelegate file_metadata_by_digest(floor_id, digests), to: Queries.Files
  defdelegate stream_file(file, acc, receive_chunk), to: Queries.Files

  defdelegate resolve_secret_headers(floor_id, headers), to: Queries.Secrets
  defdelegate stored_secret_names(floor_id, names), to: Queries.Secrets

  defdelegate notify_change, to: UseCases.Floors
  defdelegate list_floors(scope, page, runner_floor_ids), to: UseCases.Floors
  defdelegate list_all_floors(scope, page), to: UseCases.Floors
  defdelegate list_floors_by_name(scope, limit), to: UseCases.Floors
  defdelegate get_floor!(scope, id), to: UseCases.Floors
  defdelegate create_floor(scope, attrs), to: UseCases.Floors
  defdelegate update_floor(scope, floor, attrs), to: UseCases.Floors
  defdelegate delete_floor(scope, floor), to: UseCases.Floors
  defdelegate floors_due_for_hard_delete(scope), to: UseCases.Floors
  defdelegate floor_deleted?(id), to: Queries.Floors
  defdelegate hard_delete_floor(scope, id), to: UseCases.Floors

  defdelegate put_file(scope, floor_id, upload), to: UseCases.Files
  defdelegate list_files(scope, floor_id, page, attached_files), to: UseCases.Files
  defdelegate get_file(scope, floor_id, sha256, attached_files), to: UseCases.Files
  defdelegate file_readable?(scope, floor_id, sha256, attached_files), to: UseCases.Files
  defdelegate record_files(floor_id, batch), to: UseCases.Files

  defdelegate list_secrets(scope, floor_id, page), to: UseCases.Secrets
  defdelegate get_secret!(scope, floor_id, name), to: UseCases.Secrets
  defdelegate set_secret(scope, floor_id, name, value), to: UseCases.Secrets
  defdelegate delete_secret(scope, secret), to: UseCases.Secrets
  defdelegate encrypted_secrets, to: Queries.Secrets
  defdelegate replace_secret_ciphertext(secret, ciphertext), to: UseCases.Secrets
end
