defmodule MataraOps.SecretsTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures

  alias Matara.Extensions
  alias Matara.Extensions.Redacted
  alias Matara.Extensions.Storage
  alias Matara.Floors
  alias Matara.Floors.Secret
  alias Matara.Repo
  alias MataraOps.Secrets

  setup do
    {_owner, token} = owner_fixture()
    %{"id" => floor} = resource(token, :post, "/floors", %{"name" => "Sales Floor"})
    path = "/floors/#{floor}/secrets"
    resource(token, :put, path <> "/crm-token", %{"value" => "Bearer keyed"})
    original = Application.fetch_env!(:matara, :secrets_key)

    on_exit(fn ->
      Application.put_env(:matara, :secrets_key, original)
      Application.delete_env(:matara, :secrets_key_previous)
    end)

    %{
      original: original,
      token: token,
      floor: floor,
      path: path,
      headers: %{"Authorization" => %{"secret" => "crm-token"}}
    }
  end

  test "an Extension key follows MATARA_SECRETS_KEY, not SECRET_KEY_BASE", %{
    token: token,
    original: original
  } do
    key =
      resource(token, :put, "/extensions/com.example.keyed", %{"websocket_url" => "ws://x.test"})[
        "key"
      ]

    assert stored_key() == key

    {:ok, _set} =
      Storage.handle_request("com.example.keyed", "storage/set", %{"key" => "app", "value" => 1})

    endpoint = Application.fetch_env!(:matara, MataraWeb.Endpoint)
    on_exit(fn -> Application.put_env(:matara, MataraWeb.Endpoint, endpoint) end)

    Application.put_env(
      :matara,
      MataraWeb.Endpoint,
      Keyword.put(endpoint, :secret_key_base, String.duplicate("rotated-", 12))
    )

    assert stored_key() == key

    Application.put_env(:matara, :secrets_key, String.duplicate("n", 40))
    assert [%{key: nil}] = Extensions.connection_targets()

    Application.put_env(:matara, :secrets_key_previous, original)
    assert {:ok, 3} = Secrets.reencrypt_all()
    Application.delete_env(:matara, :secrets_key_previous)
    assert stored_key() == key

    assert {:ok, result} =
             Storage.handle_request("com.example.keyed", "storage/get", %{"key" => "app"})

    assert Redacted.reveal(result).value == 1
  end

  test "the previous key is read, the current key writes, re-encryption drops the previous",
       %{original: original, floor: floor, headers: h, token: token, path: path} do
    new = String.duplicate("n", 40)
    Application.put_env(:matara, :secrets_key, new)
    Application.put_env(:matara, :secrets_key_previous, original)
    assert {:ok, [{"authorization", "Bearer keyed"}]} = Floors.resolve_secret_headers(floor, h)

    resource(token, :put, path <> "/crm-new", %{"value" => "Bearer new"})
    Application.delete_env(:matara, :secrets_key_previous)
    assert {:error, :secret_unavailable} = Floors.resolve_secret_headers(floor, h)

    Application.put_env(:matara, :secrets_key_previous, original)
    assert {:ok, 2} = Secrets.reencrypt_all()
    Application.delete_env(:matara, :secrets_key_previous)
    assert {:ok, [{"authorization", "Bearer keyed"}]} = Floors.resolve_secret_headers(floor, h)
  end

  test "re-encryption changes nothing when a value is unreadable", %{floor: floor} do
    Repo.update_all(Secret, set: [ciphertext: "corrupt"])
    assert {:error, 1} = Secrets.reencrypt_all()

    assert Repo.get_by!(Secret, floor_id: floor, name: "crm-token").ciphertext ==
             "corrupt"
  end

  defp stored_key do
    [%{key: stored}] = Extensions.connection_targets()
    stored.()
  end
end
