defmodule Matara.Extensions.StorageTest do
  use Matara.DataCase, async: true

  import ExUnit.CaptureLog

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Extensions
  alias Matara.Extensions.Redacted
  alias Matara.Extensions.Storage
  alias Matara.Extensions.StorageEntry

  @identifier "com.example.storage"
  @other "com.example.storage-other"
  @registration %{"websocket_url" => "ws://storage.example/matara"}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, _registered} = Extensions.register(owner, @identifier, @registration)
    {:ok, _registered} = Extensions.register(owner, @other, @registration)
    %{owner: owner}
  end

  defp call(method, params, identifier \\ @identifier) do
    with {:ok, result} <- Storage.handle_request(identifier, method, params),
         do: {:ok, Redacted.reveal(result)}
  end

  defp set(key, value, extra \\ %{}, identifier \\ @identifier),
    do: call("storage/set", Map.merge(%{"key" => key, "value" => value}, extra), identifier)

  defp get(key, identifier \\ @identifier), do: call("storage/get", %{"key" => key}, identifier)

  defp keys(prefix \\ "", identifier \\ @identifier) do
    {:ok, %{entries: entries}} = call("storage/list", %{"prefix" => prefix}, identifier)
    Enum.map(entries, & &1.key)
  end

  test "keeps any JSON value, a stored null apart from an unset key" do
    for value <- [%{"a" => [1, %{"b" => nil}]}, [], "text", "nul \u0000", 1, 1.5, false, nil] do
      assert set("app", value) == {:ok, %{}}
      assert get("app") == {:ok, %{value: value, secret: false}}
    end

    assert get("unset") == {:ok, nil}
  end

  test "setting a key again replaces its value and its flag" do
    set("app", "first", %{"secret" => true})
    assert get("app") == {:ok, %{value: "first", secret: true}}

    set("app", "second")
    assert get("app") == {:ok, %{value: "second", secret: false}}
  end

  test "stores the value encrypted" do
    set("app", "plain-value")

    assert [%StorageEntry{ciphertext: ciphertext}] = Repo.all(StorageEntry)
    refute ciphertext =~ "plain-value"
  end

  test "lists keys under a prefix, ordered by their bytes" do
    for key <- ["b", "app/two", "app/one", "Z", "é"], do: set(key, 1)
    set("app/key", 1, %{"secret" => true})

    assert keys() == ["Z", "app/key", "app/one", "app/two", "b", "é"]

    assert {:ok, %{entries: [%{key: "app/key", secret: true} | _]}} =
             call("storage/list", %{"prefix" => "app/"})

    assert keys("app/") == ["app/key", "app/one", "app/two"]
    assert keys("none") == []
  end

  test "deletes a key, set or not" do
    set("app", 1)

    assert call("storage/delete", %{"key" => "app"}) == {:ok, %{}}
    assert call("storage/delete", %{"key" => "app"}) == {:ok, %{}}
    assert get("app") == {:ok, nil}
  end

  test "an Extension sees and changes only its own keys" do
    set("app", "mine")

    assert get("app", @other) == {:ok, nil}
    assert keys("", @other) == []

    set("app", "theirs", %{}, @other)
    call("storage/delete", %{"key" => "app"}, @other)

    assert get("app") == {:ok, %{value: "mine", secret: false}}
  end

  test "limits the size of a key" do
    refused = {:error, -32_602, "Invalid params: a key is 1 to 256 bytes of UTF-8"}
    longest = String.duplicate("é", 128)

    assert set(longest, 1) == {:ok, %{}}

    for key <- ["", longest <> "a", <<255>>] do
      assert set(key, 1) == refused
      assert get(key) == refused
      assert call("storage/delete", %{"key" => key}) == refused
    end
  end

  test "refuses a key that holds U+0000" do
    refused = {:error, -32_602, "Invalid params: a key holds no U+0000"}

    assert set("nul\u0000", 1) == refused
    assert get("nul\u0000") == refused
    assert call("storage/delete", %{"key" => "nul\u0000"}) == refused
    assert keys("nul\u0000") == []
  end

  test "limits the size of a value" do
    largest = String.duplicate("x", 65_534)

    assert set("app", largest) == {:ok, %{}}

    assert set("app", largest <> "x") ==
             {:error, -32_602, "Invalid params: a value is at most 65536 bytes as JSON"}

    assert get("app") == {:ok, %{value: largest, secret: false}}
  end

  test "limits the number of keys, and still replaces one at the limit" do
    rows =
      for number <- 1..1_000 do
        %{
          id: Matara.Ids.new_extension_storage_entry_id(),
          extension_identifier: @identifier,
          key: "key-#{number}",
          secret: false,
          ciphertext: "unread",
          updated_at: DateTime.utc_now()
        }
      end

    Repo.insert_all(StorageEntry, rows)

    assert set("one-more", 1) ==
             {:error, -32_602, "Invalid params: an Extension stores at most 1000 keys"}

    assert set("key-1", "replaced") == {:ok, %{}}
    assert get("key-1") == {:ok, %{value: "replaced", secret: false}}
    assert set("one-more", 1, %{}, @other) == {:ok, %{}}
  end

  test "a set for an Extension that is no longer registered fails as a timer's does" do
    assert set("app", 1, %{}, "com.example.gone") == {:error, -32_603, "Internal error"}
  end

  test "re-encryption leaves a row that changed or is gone since it was read" do
    set("changed", "old")
    set("gone", "old")
    read = Map.new(Storage.encrypted_values(), fn {entry, _salt} -> {entry.key, entry} end)
    set("changed", "new")
    call("storage/delete", %{"key" => "gone"})

    assert Storage.replace_ciphertext(read["changed"], "stale") == 0
    assert Storage.replace_ciphertext(read["gone"], "stale") == 0
    assert get("changed") == {:ok, %{value: "new", secret: false}}
    assert get("gone") == {:ok, nil}
  end

  test "refuses params that do not fit" do
    invalid = {:error, -32_602, "Invalid params"}

    for {method, params} <- [
          {"storage/set", %{"key" => "app"}},
          {"storage/set", %{"value" => 1}},
          {"storage/set", %{"key" => 1, "value" => 1}},
          {"storage/set", %{"key" => "app", "value" => 1, "secret" => "yes"}},
          {"storage/set", %{"key" => "app", "value" => 1, "secret" => nil}},
          {"storage/get", %{}},
          {"storage/delete", []},
          {"storage/list", %{}},
          {"storage/list", %{"prefix" => 1}}
        ] do
      assert call(method, params) == invalid
    end
  end

  test "a failure is answered and logged without the value" do
    log =
      capture_log(fn ->
        assert set("app", {:not_json, "do-not-log"}) == {:error, -32_603, "Internal error"}
      end)

    assert log =~ "storage/set of Extension #{@identifier} failed"
    refute log =~ "do-not-log"
  end

  test "disabling and registering again keep the storage, deleting drops it", %{owner: owner} do
    set("app", 1)
    set("app", 2, %{}, @other)
    extension = fn -> Extensions.get_extension!(owner, @identifier) end

    {:ok, _disabled} = Extensions.set_enabled(owner, extension.(), %{"enabled" => false})
    {:ok, _registered} = Extensions.register(owner, @identifier, @registration)
    assert get("app") == {:ok, %{value: 1, secret: false}}

    {:ok, _deleted} = Extensions.delete_extension(owner, extension.())
    {:ok, _registered} = Extensions.register(owner, @identifier, @registration)
    assert get("app") == {:ok, nil}
    assert get("app", @other) == {:ok, %{value: 2, secret: false}}
  end
end
