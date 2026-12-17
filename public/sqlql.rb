# Browser client. Callbacks receive (data, error, status) for JSON requests.
class SQLQLClient
  def initialize(endpoint, token)
    @endpoint = endpoint
    @token = token
    @method = "QUERY"
  end

  def request(method, path, payload, &callback)
    headers = { "Content-Type" => "application/json" }
    headers["Authorization"] = "Bearer #{@token}" unless @token.empty?
    options = { method: method, headers: headers }
    options[:body] = JSON.generate(payload) if payload
    delivered = false
    JS.global.fetch(path, options) do |response|
      status = response.status.to_i
      if method == "QUERY" && [405, 501].include?(status)
        @method = "POST"
        delivered = true
        request("POST", path, payload, &callback)
      else
        data = JSON.parse(response.to_binary)
        error = data["error"] || "HTTP #{status}" unless status >= 200 && status < 300
        delivered = true
        callback.call(data, error, status)
      end
    end
  rescue => e
    raise if delivered
    callback.call(nil, e.message, 0)
  end

  def query(sql, why, &callback)
    request(@method, @endpoint, { "sql" => sql, "why" => why }, &callback)
  end

  def command(name, args, confirmation = nil, &callback)
    payload = { "args" => args, "why" => "sake cellar admin UI: #{name}" }
    payload["confirmation_token"] = confirmation if confirmation
    request("POST", "#{@endpoint}/commands/#{name}", payload, &callback)
  end

  def subscribe(sql, why)
    JS.global.sqlqlStream(@endpoint, @method, @token, JSON.generate({ "sql" => sql, "why" => why }))
  end
end
