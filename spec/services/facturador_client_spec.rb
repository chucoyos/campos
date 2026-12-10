require "rails_helper"

RSpec.describe Facturador::Client do
  let(:client) do
    described_class.new(auth_url: "https://authcli.stagefacturador.com", business_url: "https://pruebas.stagefacturador.com",
                        username: "test-user", password_md5: "test-password",
                        client_id: "test-client", client_secret: "test-secret")
  end
  let(:http) { instance_double(Net::HTTP) }
  let(:response) { instance_double(Net::HTTPResponse, code: status) }
  let(:status) { "200" }
  let(:body) { '{"access_token":"token-value","refresh_token":"refresh-value","expires_in":3600}' }
  let(:requests) { [] }

  before do
    allow(Net::HTTP).to receive(:start).and_yield(http)
    allow(http).to receive(:max_retries=)
    allow(response).to receive(:read_body).and_yield(body)
    allow(http).to receive(:request) do |request, &block|
      requests << request
      block.call(response)
    end
  end

  context "al cargar credenciales" do
    let(:credentials) do
      { facturador: { username: "cifrado-user", password_md5: "cifrado-password",
                     client_id: "cifrado-client", client_secret: "cifrado-secret" } }
    end
    let(:names) { %w[FACTURADOR_USERNAME FACTURADOR_PASSWORD_MD5 FACTURADOR_CLIENT_ID FACTURADOR_CLIENT_SECRET] }

    before do
      allow(Rails.application).to receive(:credentials).and_return(credentials)
      allow(ENV).to receive(:fetch).and_call_original
      names.each { |name| allow(ENV).to receive(:fetch).with(name).and_yield }
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("FACTURADOR_AUTH_URL").and_return(nil)
      allow(ENV).to receive(:[]).with("FACTURADOR_BUSINESS_URL").and_return(nil)
    end

    it "usa las credenciales cifradas cuando no hay variables de entorno" do
      described_class.from_env.token
      expect(URI.decode_www_form(requests.sole.body).to_h).to include(
        "username" => "cifrado-user", "password" => "cifrado-password",
        "client_id" => "cifrado-client", "client_secret" => "cifrado-secret"
      )
    end

    it "da prioridad a cada variable de entorno configurada" do
      %w[env-user env-password env-client env-secret].each_with_index do |value, index|
        allow(ENV).to receive(:fetch).with(names[index]).and_return(value)
      end
      described_class.from_env.token
      expect(URI.decode_www_form(requests.sole.body).to_h).to include(
        "username" => "env-user", "password" => "env-password",
        "client_id" => "env-client", "client_secret" => "env-secret"
      )
    end

    it "permite combinar variables de entorno y credenciales cifradas" do
      allow(ENV).to receive(:fetch).with("FACTURADOR_USERNAME").and_return("env-user")
      described_class.from_env.token
      expect(URI.decode_www_form(requests.sole.body).to_h).to include(
        "username" => "env-user", "password" => "cifrado-password"
      )
    end

    it "mantiene bloqueada la emisión con las banderas desactivadas" do
      allow(ENV).to receive(:[]).with("FACTURADOR_ISSUE_ENABLED").and_return(nil)
      expect { described_class.from_env.issue(access_token: "token", issuer_id: 123, payload: {}) }
        .to raise_error(described_class::ConfigurationError)
      expect(requests).to be_empty
    end

    it "rechaza variables vacías y credenciales ausentes sin publicar sus valores" do
      allow(ENV).to receive(:fetch).with("FACTURADOR_CLIENT_SECRET").and_return("")
      expect { described_class.from_env }.to raise_error(described_class::ConfigurationError)
      allow(ENV).to receive(:fetch).with("FACTURADOR_CLIENT_SECRET").and_yield
      credentials[:facturador].delete(:client_secret)
      expect { described_class.from_env }.to raise_error(described_class::ConfigurationError) { |error|
        expect(error.message).not_to include("cifrado")
      }
      expect(requests).to be_empty
    end
  end

  it "solicita un token con los campos y ruta del proveedor sin reintentos HTTP" do
    expect(client.token["access_token"]).to eq("token-value")
    request = requests.sole
    expect(request.path).to eq("/connect/token")
    expect(request["Content-Type"]).to eq("application/x-www-form-urlencoded")
    expect(URI.decode_www_form(request.body).to_h).to include(
      "grant_type" => "password", "scope" => "offline_access openid APINegocios",
      "username" => "test-user", "password" => "test-password",
      "client_id" => "test-client", "client_secret" => "test-secret", "es_md5" => "true"
    )
    expect(http).to have_received(:max_retries=).with(0)
  end

  it "renueva el token sin reenviar usuario y contraseña" do
    client.refresh_token("previous-refresh")
    form = URI.decode_www_form(requests.sole.body).to_h
    expect(form).to include("grant_type" => "refresh_token", "refresh_token" => "previous-refresh")
    expect(form).not_to have_key("username")
    expect(form).not_to have_key("password")
  end

  it "bloquea la emisión sin la bandera explícita" do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("FACTURADOR_ISSUE_ENABLED").and_return(nil)
    expect { client.issue(access_token: "token", issuer_id: 123, payload: { version: "4.0" }) }
      .to raise_error(described_class::ConfigurationError)
    expect(requests).to be_empty
  end

  it "emite sin depender de la antigua bandera fiscal y no prueba rutas alternativas" do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("FACTURADOR_ISSUE_ENABLED").and_return("true")
    allow(ENV).to receive(:[]).with("FACTURADOR_FISCAL_VALIDATED").and_return(nil)
    client.issue(access_token: "token", issuer_id: 123, payload: { version: "4.0" })
    request = requests.sole
    expect(request.path).to eq("/BusinessEmision/api/v1/emisores/123/comprobantes?emitir=true")
    expect(request["Authorization"]).to eq("Bearer token")
    expect(request["Content-Type"]).to eq("application/json")
    expect(JSON.parse(request.body)).to eq({ "version" => "4.0" })
    expect(http).to have_received(:max_retries=).with(0)
  end

  context "al cancelar un CFDI" do
    let(:uuid) { "7a663b0c-50c5-4765-a8eb-fcce47091062" }
    let(:body) { '{"esValido":true,"uuid":"7a663b0c-50c5-4765-a8eb-fcce47091062","subEstatusId":4}' }

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("FACTURADOR_CANCEL_ENABLED").and_return("true")
    end

    it "usa DELETE y envía el motivo sin borrar datos locales" do
      client.cancel(access_token: "token", issuer_id: 123, uuid: uuid, motive: "02")
      request = requests.sole
      expect(request).to be_a(Net::HTTP::Delete)
      expect(request.path).to eq("/BusinessEmision/api/v1/emisores/123/comprobantes/#{uuid}")
      expect(JSON.parse(request.body)).to eq("motivo" => "02")
    end

    it "incluye el folio sustituto únicamente para el motivo 01" do
      replacement = "11b7d4c9-690f-4a19-9d65-7ebed8e2ed70"
      client.cancel(access_token: "token", issuer_id: 123, uuid: uuid, motive: "01", replacement_uuid: replacement)
      expect(JSON.parse(requests.sole.body)).to eq(
        "motivo" => "01", "folioSustitucion" => replacement
      )
      expect {
        client.cancel(access_token: "token", issuer_id: 123, uuid: uuid, motive: "02", replacement_uuid: replacement)
      }.to raise_error(ArgumentError)
    end

    it "bloquea la petición si la cancelación está deshabilitada" do
      allow(ENV).to receive(:[]).with("FACTURADOR_CANCEL_ENABLED").and_return(nil)
      expect {
        client.cancel(access_token: "token", issuer_id: 123, uuid: uuid, motive: "03")
      }.to raise_error(described_class::ConfigurationError)
      expect(requests).to be_empty
    end
  end

  context "al consultar el emisor" do
    let(:body) { '{"emisorid":123}' }

    it "usa el token y valida el identificador" do
      expect(client.issuer_id(access_token: "token-value")).to eq("123")
      expect(requests.sole.path).to eq("/connect/userinfo")
      expect(requests.sole["Authorization"]).to eq("Bearer token-value")
    end

    it "verifica el RFC de la cuenta cuando se solicita para emitir" do
      allow(response).to receive(:read_body).and_yield('{"emisorid":123,"rfc":"GOYA780416GM0"}')
      expect(client.issuer_id(access_token: "token", expected_rfc: "GOYA780416GM0")).to eq("123")
      expect { client.issuer_id(access_token: "token", expected_rfc: "OTRO") }
        .to raise_error(described_class::ResponseError, I18n.t("cfdi_invoices.provider.issuer_mismatch"))
    end
  end

  context "al descargar PDF" do
    let(:uuid) { "7a663b0c-50c5-4765-a8eb-fcce47091062" }

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("FACTURADOR_DOCUMENT_SYNC_ENABLED").and_return("true")
    end

    it "rechaza URLs que no sean HTTPS o que incluyan credenciales antes de conectarse" do
      [ "http://files.example.test/a.pdf", "https://user:secret@files.example.test/a.pdf", "not a url" ].each do |url|
        expect { client.download_pdf(url: url) }.to raise_error(described_class::ResponseError, I18n.t("cfdi_invoices.documents.invalid_pdf"))
      end
      expect(requests).to be_empty
    end

    it "solicita la generación y la URL con el UUID en mayúsculas" do
      client.generate_pdf(access_token: "token", issuer_id: 123, uuid: uuid)
      allow(response).to receive(:read_body).and_yield('"https://files.example.test/doc.pdf"')
      expect(client.pdf_url(access_token: "token", issuer_id: 123, uuid: uuid))
        .to eq("https://files.example.test/doc.pdf")
      expect(requests.map(&:path)).to eq([
        "/BusinessEmision/api/v1/emisores/123/pdfs/#{uuid.upcase}",
        "/BusinessEmision/api/v1/emisores/123/comprobantes/#{uuid.upcase}/pdf"
      ])
    end
  end

  context "al descargar XML" do
    let(:body) { "<xml/>" }
    let(:uuid) { "7a663b0c-50c5-4765-a8eb-fcce47091062" }

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("FACTURADOR_DOCUMENT_SYNC_ENABLED").and_return("true")
    end

    context "al enviar correo" do
      let(:uuid) { "7a663b0c-50c5-4765-a8eb-fcce47091062" }

      before do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("FACTURADOR_EMAIL_ENABLED").and_return("true")
        allow(ENV).to receive(:[]).with("FACTURADOR_EMAIL_CONTRACT_VALIDATED").and_return("true")
      end

      it "consulta solo el UUID indicado y preserva la precisión decimal del resumen" do
        allow(response).to receive(:read_body).and_yield('{"resumenComprobante":[{"total":1234567890123456.78}]}')
        result = client.invoice_summary(access_token: "token", issuer_id: 123, uuid: uuid, from: 100, to: 200)
        expect(result["resumenComprobante"].sole["total"]).to eq(BigDecimal("1234567890123456.78"))
        path = URI.parse(requests.sole.path)
        expect(path.path).to eq("/BusinessEmision/api/v1/emisores/123/comprobantes")
        expect(URI.decode_www_form(path.query).to_h).to include("uuid" => uuid, "finicial" => "100", "ffinal" => "200")
        expect(requests.sole["Authorization"]).to eq("Bearer token")
      end

      it "lista comprobantes por ventana y valida el rango antes de enviar" do
        allow(response).to receive(:read_body).and_yield('{"numeroComprobantes":0,"resumenComprobante":[]}')
        expect(client.search_invoices(access_token: "token", issuer_id: 123, from: 100, to: 200, take: 100))
          .to include("numeroComprobantes" => 0)
        query = URI.decode_www_form(URI.parse(requests.sole.path).query).to_h
        expect(query).to include("finicial" => "100", "ffinal" => "200", "take" => "100")
        expect { client.search_invoices(access_token: "token", issuer_id: 123, from: 200, to: 100) }.to raise_error(ArgumentError)
        expect { client.search_invoices(access_token: "token", issuer_id: 123, from: 1, to: 2, take: 101) }.to raise_error(ArgumentError)
        expect(requests.size).to eq(1)
      end

      it "envía una sola vez y acepta booleanos JSON sin habilitar reintentos HTTP" do
        allow(response).to receive(:read_body).and_yield("true")
        expect(client.send_invoice_email(access_token: "token", issuer_id: 123, payload: { para: "cliente@example.com" })).to be(true)
        expect(requests.sole.path).to eq("/BusinessEmision/api/v1/emisores/123/enviocorreo")
        expect(http).to have_received(:max_retries=).with(0)
      end

      it "requiere ambas banderas y rechaza identificadores inválidos antes de enviar" do
        allow(ENV).to receive(:[]).with("FACTURADOR_EMAIL_CONTRACT_VALIDATED").and_return(nil)
        expect { client.send_invoice_email(access_token: "token", issuer_id: 123, payload: { para: "a" }) }
          .to raise_error(described_class::ConfigurationError)
        allow(ENV).to receive(:[]).with("FACTURADOR_EMAIL_CONTRACT_VALIDATED").and_return("true")
        expect { client.invoice_summary(access_token: "token", issuer_id: "../1", uuid: uuid, from: 100, to: 200) }
          .to raise_error(ArgumentError)
        expect { client.send_invoice_email(access_token: "token", issuer_id: 123, payload: {}) }.to raise_error(ArgumentError)
        expect(requests).to be_empty
      end
    end

    it "usa la ruta fija del proveedor y limita la respuesta" do
      expect(client.download_xml(access_token: "token", issuer_id: 123, uuid: uuid)).to eq(body)
      expect(requests.sole.path).to eq("/BusinessEmision/api/v1/emisores/123/descargacomprobantes/#{uuid.upcase}?tipoContenido=xml")
      expect(requests.sole["Authorization"]).to eq("Bearer token")
      allow(response).to receive(:read_body).and_yield("x" * (Facturador::InvoiceXmlValidator::MAX_BYTES + 1))
      expect { client.download_xml(access_token: "token", issuer_id: 123, uuid: uuid) }
        .to raise_error(described_class::ResponseError)
    end

    it "rechaza identificadores inválidos y no descarga si está deshabilitado" do
      expect { client.download_xml(access_token: "token", issuer_id: "../123", uuid: uuid) }.to raise_error(ArgumentError)
      expect { client.download_xml(access_token: "token", issuer_id: 123, uuid: "../xml") }.to raise_error(ArgumentError)
      allow(ENV).to receive(:[]).with("FACTURADOR_DOCUMENT_SYNC_ENABLED").and_return(nil)
      expect { client.download_xml(access_token: "token", issuer_id: 123, uuid: uuid) }
        .to raise_error(described_class::ConfigurationError)
      expect(requests).to be_empty
    end
  end

  context "con un error HTTP" do
    let(:status) { "401" }
    let(:body) { '{"secret":"test-secret"}' }

    it "expone el código sin incluir la respuesta ni credenciales" do
      expect { client.token }.to raise_error(described_class::HttpError) { |error|
        expect(error.status).to eq(401)
        expect(error.message).not_to include("test-secret")
      }
    end
  end

  it "rechaza JSON inválido, tokens ausentes y respuestas excesivas" do
    [ "no-json", "{}", '{"access_token":{"bad":"token"}}', "x" * (described_class::MAX_RESPONSE_BYTES + 1) ].each do |invalid|
      allow(response).to receive(:read_body).and_yield(invalid)
      expect { client.token }.to raise_error(described_class::ResponseError)
    end
  end

  it "rechaza tokens no válidos antes de construir encabezados" do
    expect { client.issuer_id(access_token: "token\nheader") }.to raise_error(ArgumentError)
    expect(requests).to be_empty
  end

  it "rechaza URLs inseguras o con credenciales" do
    expect {
      described_class.new(auth_url: "http://auth.example.test", business_url: "https://api.example.test",
                          username: "u", password_md5: "p", client_id: "c", client_secret: "s")
    }.to raise_error(described_class::ConfigurationError)
    expect {
      described_class.new(auth_url: "https://user:secret@auth.example.test", business_url: "https://api.example.test",
                          username: "u", password_md5: "p", client_id: "c", client_secret: "s")
    }.to raise_error(described_class::ConfigurationError)
  end

  it "expone un error de red sanitizado" do
    allow(Net::HTTP).to receive(:start).and_raise(Net::ReadTimeout.new("test-secret"))
    expect { client.token }.to raise_error(described_class::NetworkError) { |error|
      expect(error.message).not_to include("test-secret")
      expect(error.cause).to be_nil
    }
  end

  it "impide usar el ambiente productivo en pruebas o sandbox en producción" do
    expect {
      described_class.new(auth_url: "https://auth.facturador.com", business_url: "https://api.facturador.com",
                          username: "u", password_md5: "p", client_id: "c", client_secret: "s")
    }.to raise_error(described_class::ConfigurationError)
    allow(Rails).to receive(:env).and_return(ActiveSupport::StringInquirer.new("production"))
    expect {
      described_class.new(auth_url: described_class::SANDBOX_AUTH_URL, business_url: described_class::SANDBOX_BUSINESS_URL,
                          username: "u", password_md5: "p", client_id: "c", client_secret: "s")
    }.to raise_error(described_class::ConfigurationError)
  end
end
