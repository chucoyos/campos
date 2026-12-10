require "json"
require "bigdecimal"
require "net/http"
require "uri"

module Facturador
  class Client
    class Error < StandardError; end
    class ConfigurationError < Error; end
    class NetworkError < Error; end
    class ResponseError < Error; end

    class HttpError < Error
      attr_reader :status, :body

      def initialize(status, body = nil)
        @status = status
        @body = body
        super(I18n.t("cfdi_invoices.provider.http_error", status: status))
      end
    end

    SANDBOX_AUTH_URL = "https://authcli.stagefacturador.com".freeze
    SANDBOX_BUSINESS_URL = "https://pruebas.stagefacturador.com".freeze
    MAX_RESPONSE_BYTES = 1.megabyte
    MAX_ERROR_BODY_BYTES = 4.kilobytes
    PDF_MAX_BYTES = 10.megabytes

    def self.from_env
      sandbox = Rails.env.development? || Rails.env.test? || Rails.env.staging?
      new(
        auth_url: ENV["FACTURADOR_AUTH_URL"].presence || (SANDBOX_AUTH_URL if sandbox),
        business_url: ENV["FACTURADOR_BUSINESS_URL"].presence || (SANDBOX_BUSINESS_URL if sandbox),
        username: credential("FACTURADOR_USERNAME", :username),
        password_md5: credential("FACTURADOR_PASSWORD_MD5", :password_md5),
        client_id: credential("FACTURADOR_CLIENT_ID", :client_id),
        client_secret: credential("FACTURADOR_CLIENT_SECRET", :client_secret)
      )
    end

    def self.credential(name, key)
      ENV.fetch(name) { Rails.application.credentials.dig(:facturador, key) }
    end
    private_class_method :credential

    def initialize(auth_url:, business_url:, username:, password_md5:, client_id:, client_secret:)
      @auth_url = validate_url(auth_url)
      @business_url = validate_url(business_url)
      validate_environment!
      @credentials = { username: username, password: password_md5, client_id: client_id, client_secret: client_secret }
      raise ConfigurationError, I18n.t("cfdi_invoices.provider.missing_credentials") if @credentials.values.any?(&:blank?)
    end

    def token
      form = @credentials.merge(grant_type: "password", scope: "offline_access openid APINegocios", es_md5: true)
      response = post_form(@auth_url, "/connect/token", form)
      validate_token(response)
    end

    def refresh_token(refresh_token)
      raise ArgumentError, I18n.t("cfdi_invoices.provider.missing_token") unless valid_token?(refresh_token)

      form = @credentials.slice(:client_id, :client_secret).merge(grant_type: "refresh_token", refresh_token: refresh_token)
      response = post_form(@auth_url, "/connect/token", form)
      validate_token(response)
    end

    def issuer_id(access_token:, expected_rfc: nil)
      raise ArgumentError, I18n.t("cfdi_invoices.provider.missing_token") unless valid_token?(access_token)

      uri = URI.join(@auth_url, "/connect/userinfo")
      request = Net::HTTP::Get.new(uri)
      request["Authorization"] = "Bearer #{access_token}"
      response = request_json(uri, request)
      id = response["emisorid"]
      raise ResponseError, I18n.t("cfdi_invoices.provider.invalid_response") unless id.to_s.match?(/\A[1-9][0-9]*\z/)
      if expected_rfc && (!response["rfc"].is_a?(String) || !response["rfc"].casecmp?(expected_rfc))
        raise ResponseError, I18n.t("cfdi_invoices.provider.issuer_mismatch")
      end

      id.to_s
    end

    def issue(access_token:, issuer_id:, payload:)
      ensure_issue_enabled!
      raise ArgumentError, I18n.t("cfdi_invoices.provider.missing_token") unless valid_token?(access_token)
      unless issuer_id.to_s.match?(/\A[1-9][0-9]*\z/) && payload.is_a?(Hash) && payload.present?
        raise ArgumentError, I18n.t("cfdi_invoices.provider.invalid_payload")
      end

      uri = URI.join(@business_url, "/BusinessEmision/api/v1/emisores/#{issuer_id}/comprobantes")
      uri.query = URI.encode_www_form(emitir: true)
      request = Net::HTTP::Post.new(uri)
      request["Authorization"] = "Bearer #{access_token}"
      request["Content-Type"] = "application/json"
      request.body = JSON.generate(payload)
      request_json(uri, request)
    end

    def cancel(access_token:, issuer_id:, uuid:, motive:, replacement_uuid: nil)
      ensure_cancel_enabled!
      raise ArgumentError, I18n.t("cfdi_invoices.provider.missing_token") unless valid_token?(access_token)
      unless issuer_id.to_s.match?(/\A[1-9][0-9]*\z/) && uuid.is_a?(String) &&
             CfdiInvoice::UUID_FORMAT.match?(uuid) && CfdiInvoice::CANCELLATION_MOTIVES.include?(motive) &&
             ((motive == "01" && replacement_uuid.is_a?(String) && CfdiInvoice::UUID_FORMAT.match?(replacement_uuid)) ||
              (motive != "01" && replacement_uuid.nil?))
        raise ArgumentError, I18n.t("cfdi_invoices.cancellation.invalid_request")
      end

      uri = URI.join(@business_url, "/BusinessEmision/api/v1/emisores/#{issuer_id}/comprobantes/#{uuid}")
      request = Net::HTTP::Delete.new(uri)
      request["Authorization"] = "Bearer #{access_token}"
      request["Content-Type"] = "application/json"
      request.body = JSON.generate(
        { "motivo" => motive, "folioSustitucion" => replacement_uuid }.compact
      )
      request_json(uri, request)
    end

    def ensure_issue_enabled!
      unless ENV["FACTURADOR_ISSUE_ENABLED"] == "true"
        raise ConfigurationError, I18n.t("cfdi_invoices.provider.issue_disabled")
      end
    end

    def download_xml(access_token:, issuer_id:, uuid:)
      ensure_document_sync_enabled!
      validate_document_arguments!(access_token, issuer_id, uuid, "cfdi_invoices.documents.invalid_xml")

      uri = URI.join(@business_url, "/BusinessEmision/api/v1/emisores/#{issuer_id}/descargacomprobantes/#{uuid.upcase}")
      uri.query = URI.encode_www_form(tipoContenido: "xml")
      request = Net::HTTP::Get.new(uri)
      request["Authorization"] = "Bearer #{access_token}"
      request_body(uri, request, accept: "application/xml", limit: InvoiceXmlValidator::MAX_BYTES)
    end

    # Solicita al proveedor generar el PDF del comprobante; la URL se obtiene con #pdf_url.
    def generate_pdf(access_token:, issuer_id:, uuid:)
      ensure_document_sync_enabled!
      validate_document_arguments!(access_token, issuer_id, uuid, "cfdi_invoices.documents.invalid_pdf")

      uri = URI.join(@business_url, "/BusinessEmision/api/v1/emisores/#{issuer_id}/pdfs/#{uuid.upcase}")
      request = Net::HTTP::Post.new(uri)
      request["Authorization"] = "Bearer #{access_token}"
      request["Content-Type"] = "application/json"
      request.body = "{}"
      request_body(uri, request, accept: "application/json", limit: MAX_RESPONSE_BYTES)
      nil
    end

    def pdf_url(access_token:, issuer_id:, uuid:)
      ensure_document_sync_enabled!
      validate_document_arguments!(access_token, issuer_id, uuid, "cfdi_invoices.documents.invalid_pdf")

      uri = URI.join(@business_url, "/BusinessEmision/api/v1/emisores/#{issuer_id}/comprobantes/#{uuid.upcase}/pdf")
      request = Net::HTTP::Get.new(uri)
      request["Authorization"] = "Bearer #{access_token}"
      parse_pdf_url(request_body(uri, request, accept: "application/json", limit: MAX_RESPONSE_BYTES))
    end

    # La URL devuelta por el proveedor se descarga sin credenciales; solo se acepta HTTPS sin usuario.
    def download_pdf(url:)
      ensure_document_sync_enabled!
      uri = URI.parse(url.to_s)
      unless uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil?
        raise ResponseError, I18n.t("cfdi_invoices.documents.invalid_pdf")
      end

      request = Net::HTTP::Get.new(uri)
      request_body(uri, request, accept: "application/pdf", limit: PDF_MAX_BYTES)
    rescue URI::InvalidURIError
      raise ResponseError, I18n.t("cfdi_invoices.documents.invalid_pdf")
    end

    def ensure_email_enabled!
      unless ENV["FACTURADOR_EMAIL_ENABLED"] == "true" && ENV["FACTURADOR_EMAIL_CONTRACT_VALIDATED"] == "true"
        raise ConfigurationError, I18n.t("cfdi_invoices.email.disabled")
      end
    end

    def ensure_cancel_enabled!
      unless ENV["FACTURADOR_CANCEL_ENABLED"] == "true"
        raise ConfigurationError, I18n.t("cfdi_invoices.cancellation.disabled")
      end
    end

    def invoice_summary(access_token:, issuer_id:, uuid:, from:, to:)
      ensure_email_enabled!
      raise ArgumentError, I18n.t("cfdi_invoices.provider.missing_token") unless valid_token?(access_token)
      unless issuer_id.to_s.match?(/\A[1-9][0-9]*\z/) && uuid.is_a?(String) && CfdiInvoice::UUID_FORMAT.match?(uuid) &&
             from.is_a?(Integer) && to.is_a?(Integer) && from >= 0 && to >= from
        raise ArgumentError, I18n.t("cfdi_invoices.email.invalid_summary")
      end

      uri = URI.join(@business_url, "/BusinessEmision/api/v1/emisores/#{issuer_id}/comprobantes")
      uri.query = URI.encode_www_form(finicial: from, ffinal: to, nocomprobante: 0, tipoConfirmacionId: 0,
                                      skip: 0, take: 10, uuid: uuid)
      request = Net::HTTP::Get.new(uri)
      request["Authorization"] = "Bearer #{access_token}"
      request_json(uri, request, decimal_class: BigDecimal)
    end

    def search_invoices(access_token:, issuer_id:, from:, to:, take: 50)
      raise ArgumentError, I18n.t("cfdi_invoices.provider.missing_token") unless valid_token?(access_token)
      unless issuer_id.to_s.match?(/\A[1-9][0-9]*\z/) && from.is_a?(Integer) && to.is_a?(Integer) &&
             from >= 0 && to >= from && take.is_a?(Integer) && take.between?(1, 100)
        raise ArgumentError, I18n.t("cfdi_invoices.email.invalid_summary")
      end

      uri = URI.join(@business_url, "/BusinessEmision/api/v1/emisores/#{issuer_id}/comprobantes")
      uri.query = URI.encode_www_form(finicial: from, ffinal: to, nocomprobante: 0, tipoConfirmacionId: 0,
                                      skip: 0, take: take)
      request = Net::HTTP::Get.new(uri)
      request["Authorization"] = "Bearer #{access_token}"
      request_json(uri, request)
    end

    def send_invoice_email(access_token:, issuer_id:, payload:)
      ensure_email_enabled!
      raise ArgumentError, I18n.t("cfdi_invoices.provider.missing_token") unless valid_token?(access_token)
      unless issuer_id.to_s.match?(/\A[1-9][0-9]*\z/) && payload.is_a?(Hash) && payload.present?
        raise ArgumentError, I18n.t("cfdi_invoices.provider.invalid_payload")
      end

      uri = URI.join(@business_url, "/BusinessEmision/api/v1/emisores/#{issuer_id}/enviocorreo")
      request = Net::HTTP::Post.new(uri)
      request["Authorization"] = "Bearer #{access_token}"
      request["Content-Type"] = "application/json"
      request.body = JSON.generate(payload)
      request_json(uri, request, allow_boolean: true)
    end

    private

    def validate_url(value)
      uri = URI.parse(value.to_s)
      unless uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil? && uri.query.nil? && uri.fragment.nil? &&
             uri.path.in?([ "", "/" ])
        raise ConfigurationError, I18n.t("cfdi_invoices.provider.invalid_url")
      end
      uri.to_s
    rescue URI::InvalidURIError
      raise ConfigurationError, I18n.t("cfdi_invoices.provider.invalid_url"), cause: nil
    end

    def validate_environment!
      hosts = [ @auth_url, @business_url ].map { |url| URI.parse(url).host.downcase }
      sandbox_hosts = hosts.map { |host| host == "stagefacturador.com" || host.end_with?(".stagefacturador.com") }
      if Rails.env.production? ? sandbox_hosts.any? : !sandbox_hosts.all?
        raise ConfigurationError, I18n.t("cfdi_invoices.provider.environment_mismatch")
      end
    end

    def validate_token(response)
      raise ResponseError, I18n.t("cfdi_invoices.provider.invalid_response") unless valid_token?(response["access_token"])
      response
    end

    def valid_token?(value)
      value.is_a?(String) && value.present? && !value.match?(/[[:cntrl:]]/)
    end

    def ensure_document_sync_enabled!
      raise ConfigurationError, I18n.t("cfdi_invoices.provider.documents_disabled") unless ENV["FACTURADOR_DOCUMENT_SYNC_ENABLED"] == "true"
    end

    def validate_document_arguments!(access_token, issuer_id, uuid, message_key)
      raise ArgumentError, I18n.t("cfdi_invoices.provider.missing_token") unless valid_token?(access_token)
      return if issuer_id.to_s.match?(/\A[1-9][0-9]*\z/) && uuid.is_a?(String) && CfdiInvoice::UUID_FORMAT.match?(uuid)

      raise ArgumentError, I18n.t(message_key)
    end

    # El proveedor puede responder la URL como texto plano, cadena JSON o objeto con `url`/`pdfUrl`.
    def parse_pdf_url(raw)
      value = raw.to_s.strip
      if value.start_with?("{", "[", "\"")
        parsed = JSON.parse(value)
        value = parsed.is_a?(Hash) ? parsed.values_at("url", "pdfUrl").compact.first : parsed
      end
      url = value.to_s.strip
      raise ResponseError, I18n.t("cfdi_invoices.documents.invalid_pdf") unless url.start_with?("https://")

      url
    rescue JSON::ParserError
      raise ResponseError, I18n.t("cfdi_invoices.provider.invalid_response")
    end

    def post_form(base_url, path, values)
      uri = URI.join(base_url, path)
      request = Net::HTTP::Post.new(uri)
      request["Content-Type"] = "application/x-www-form-urlencoded"
      request.body = URI.encode_www_form(values)
      request_json(uri, request)
    end

    def request_json(uri, request, allow_boolean: false, decimal_class: nil)
      body = request_body(uri, request, accept: "application/json", limit: MAX_RESPONSE_BYTES)
      result = decimal_class ? JSON.parse(body, decimal_class: decimal_class) : JSON.parse(body)
      unless result.is_a?(Hash) || (allow_boolean && (result == true || result == false))
        raise ResponseError, I18n.t("cfdi_invoices.provider.invalid_response")
      end
      result
    rescue JSON::ParserError
      raise ResponseError, I18n.t("cfdi_invoices.provider.invalid_response"), cause: nil
    end

    def request_body(uri, request, accept:, limit:)
      request["Accept"] = accept
      status = nil
      body = +""
      Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 30) do |http|
        http.max_retries = 0
        http.request(request) do |response|
          status = response.code.to_i
          response.read_body do |chunk|
            raise ResponseError, I18n.t("cfdi_invoices.provider.response_too_large") if body.bytesize + chunk.bytesize > limit
            body << chunk
          end
        end
      end
      raise HttpError.new(status, body.byteslice(0, MAX_ERROR_BODY_BYTES).scrub) unless (200..299).cover?(status)
      body
    rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, IOError, EOFError, SystemCallError, OpenSSL::SSL::SSLError
      raise NetworkError, I18n.t("cfdi_invoices.provider.network_error"), cause: nil
    end
  end
end
