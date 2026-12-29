defmodule Ternlo.Registry do
  @moduledoc "Static signed source registry. Only explicit resolution or fetch accesses the network."
  alias Ternlo.Metadata
  @limit 2_097_152
  def fail(message), do: Mix.raise("K1101 " <> message)
  def hash(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)
  def encode(value), do: Metadata.encode(value) <> "\n"

  def decode(bytes) do
    case JSON.decode(bytes) do
      {:ok, data} -> data
      _ -> fail("invalid package JSON")
    end
  end

  def read(path) do
    case File.lstat(path) do
      {:ok, %{type: :regular, size: size}} when size <= @limit -> File.read!(path)
      _ -> fail("missing, linked or oversized file #{path}")
    end
  end

  def directory(path) do
    unless match?({:ok, %{type: :directory}}, File.lstat(path)),
      do: fail("invalid directory #{path}")

    path
  end

  def mkdir(path) do
    case File.mkdir(path) do
      :ok -> path
      {:error, :eexist} -> directory(path)
      {:error, reason} -> fail("#{path} #{reason}")
    end
  end

  def replace(path, data) do
    tmp = path <> "." <> Base.url_encode64(:crypto.strong_rand_bytes(12))
    File.write!(tmp, data, [:exclusive])
    File.rename!(tmp, path)
  end

  def keygen(path) do
    {public, private} = :crypto.generate_key(:eddsa, :ed25519)
    # Create a private directory before writing any key material.
    File.mkdir!(path)
    File.chmod!(path, 0o700)
    File.write!(Path.join(path, "signing.key"), private, [:exclusive])
    File.chmod!(Path.join(path, "signing.key"), 0o600)
    Base.encode64(public)
  end

  defp payload(body), do: "Ternlo source v1\n" <> encode(body)

  def publish(body, registry, key) do
    %{"manifest" => %{"name" => name, "version" => v}} = body
    private = read(key)
    unless byte_size(private) == 32, do: fail("invalid signing key")
    {public, _} = :crypto.generate_key(:eddsa, :ed25519, private)
    sig = :crypto.sign(:eddsa, :none, payload(body), [private, :ed25519])

    blob =
      encode(%{
        "body" => body,
        "publisher" => Base.encode64(public),
        "signature" => Base.encode64(sig)
      })

    if byte_size(blob) > @limit, do: fail("package exceeds 2 MiB")
    File.mkdir_p!(registry)
    dir = mkdir(Path.join(directory(registry), name))
    file = Path.join(dir, v <> ".json")

    case File.write(file, blob, [:exclusive]) do
      :ok -> :ok
      {:error, :eexist} -> if read(file) != blob, do: fail("immutable version #{name}@#{v}")
      _ -> fail("cannot publish #{name}")
    end

    versions =
      for f <- File.ls!(dir),
          String.ends_with?(f, ".json"),
          f != "index.json",
          do: Path.rootname(f)

    replace(Path.join(dir, "index.json"), encode(Enum.sort(versions)))
    hash(blob)
  end

  def verify(blob, name, v, pin) do
    with %{
           "body" => %{"manifest" => %{"name" => ^name, "version" => ^v}} = body,
           "publisher" => ^pin,
           "signature" => sig
         } = obj <- decode(blob),
         true <- map_size(obj) == 3 and is_binary(pin) and is_binary(sig) and encode(obj) == blob,
         {:ok, <<key::binary-size(32)>>} <- Base.decode64(pin),
         {:ok, <<signature::binary-size(64)>>} <- Base.decode64(sig),
         true <- :crypto.verify(:eddsa, :none, payload(body), signature, [key, :ed25519]) do
      body
    else
      _ -> fail("invalid publisher or signature for #{name}@#{v}")
    end
  end

  defp get(root, registry, name, file) do
    unless is_binary(registry) and registry != "", do: fail("no registry for #{name}")
    uri = URI.parse(registry)

    cond do
      is_nil(uri.scheme) ->
        read(Path.join([Path.expand(registry, root), name, file]))

      uri.scheme == "https" and
        is_binary(uri.host) and is_nil(uri.userinfo) and is_nil(uri.query) and
          is_nil(uri.fragment) ->
        url = String.trim_trailing(registry, "/") <> "/" <> name <> "/" <> file

        case System.cmd("curl", [
               "-q",
               "--proto",
               "=https",
               "--silent",
               "--fail",
               "--globoff",
               "--max-time",
               "15",
               "--max-filesize",
               to_string(@limit),
               "--",
               url
             ]) do
          {data, 0} when byte_size(data) <= @limit -> data
          _ -> fail("registry request failed for #{name}/#{file}")
        end

      true ->
        fail("use a local registry or HTTPS")
    end
  end

  def versions(root, config, name) do
    unless is_binary(config["publishers"][name]), do: fail("missing publisher pin for #{name}")
    versions = get(root, config["registry"], name, "index.json") |> decode()
    unless is_list(versions) and length(versions) <= 256, do: fail("invalid registry index")
    versions
  end

  def load(root, config, name, v, mode, digest \\ nil) do
    dir = Path.join(root, ".ternlo")

    blob =
      if mode == :offline do
        read(Path.join(directory(dir), digest <> ".json"))
      else
        get(root, config["registry"], name, v <> ".json")
      end

    sha = hash(blob)
    if digest && digest != sha, do: fail("registry digest mismatch for #{name}")
    body = verify(blob, name, v, config["publishers"][name])
    if mode != :offline, do: replace(Path.join(mkdir(dir), sha <> ".json"), blob)
    {body, sha}
  end
end
