class ClientFiscalCatalog
  TAX_REGIMES = {
    "601" => "General de Ley Personas Morales",
    "603" => "Personas Morales con Fines no Lucrativos",
    "605" => "Sueldos y Salarios e Ingresos Asimilados a Salarios",
    "606" => "Arrendamiento",
    "608" => "Demás ingresos",
    "610" => "Residentes en el Extranjero sin Establecimiento Permanente en México",
    "611" => "Ingresos por Dividendos (socios y accionistas)",
    "612" => "Personas Físicas con Actividades Empresariales y Profesionales",
    "614" => "Ingresos por intereses",
    "616" => "Sin obligaciones fiscales",
    "620" => "Sociedades Cooperativas de Producción que optan por diferir sus ingresos",
    "621" => "Incorporación Fiscal",
    "622" => "Actividades Agrícolas, Ganaderas, Silvícolas y Pesqueras",
    "623" => "Opcional para Grupos de Sociedades",
    "624" => "Coordinados",
    "625" => "Régimen de las Actividades Empresariales con ingresos a través de Plataformas Tecnológicas",
    "626" => "Régimen Simplificado de Confianza"
  }.freeze

  CFDI_USES = {
    "CP01" => "Pagos",
    "CN01" => "Nómina",
    "D01" => "Honorarios médicos, dentales y gastos hospitalarios",
    "D02" => "Gastos médicos por incapacidad o discapacidad",
    "D03" => "Gastos funerales",
    "D04" => "Donativos",
    "D05" => "Intereses reales efectivamente pagados por créditos hipotecarios (casa habitación)",
    "D06" => "Aportaciones voluntarias al SAR",
    "D07" => "Primas por seguros de gastos médicos",
    "D08" => "Gastos de transportación escolar obligatoria",
    "D09" => "Depósitos en cuentas para el ahorro, primas que tengan como base planes de pensiones",
    "D10" => "Pagos por servicios educativos (colegiaturas)",
    "G01" => "Adquisición de mercancías",
    "G02" => "Devoluciones, descuentos o bonificaciones",
    "G03" => "Gastos en general",
    "I01" => "Construcciones",
    "I02" => "Mobilario y equipo de oficina por inversiones",
    "I03" => "Equipo de transporte",
    "I04" => "Equipo de computo y accesorios",
    "I05" => "Dados, troqueles, moldes, matrices y herramental",
    "I06" => "Comunicaciones telefónicas",
    "I07" => "Comunicaciones satelitales",
    "I08" => "Otra maquinaria y equipo",
    "S01" => "Sin efectos fiscales"
  }.sort.to_h.freeze

  PAYMENT_FORMS = {
    "01" => "Efectivo",
    "02" => "Cheque nominativo",
    "03" => "Transferencia electrónica de fondos",
    "04" => "Tarjeta de crédito",
    "05" => "Monedero electrónico",
    "06" => "Dinero electrónico",
    "08" => "Vales de despensa",
    "12" => "Dación en pago",
    "13" => "Pago por subrogación",
    "14" => "Pago por consignación",
    "15" => "Condonación",
    "17" => "Compensación",
    "23" => "Novación",
    "24" => "Confusión",
    "25" => "Remisión de deuda",
    "26" => "Prescripción o caducidad",
    "27" => "A satisfacción del acreedor",
    "28" => "Tarjeta de débito",
    "29" => "Tarjeta de servicios",
    "30" => "Aplicación de anticipos",
    "31" => "Intermediario pagos",
    "99" => "Por definir"
  }.freeze

  PAYMENT_METHODS = {
    "PPD" => "Pago en parcialidades o diferido",
    "PUE" => "Pago en una sola exhibición"
  }.freeze

  COUNTRIES = ISO3166::Country.all.to_h { |country| [ country.alpha3, country.translation("es") ] }
    .merge("ZZZ" => "ZZZ").sort.to_h.freeze

  MEXICAN_STATES = {
    "AGU" => "Aguascalientes",
    "BCN" => "Baja California",
    "BCS" => "Baja California Sur",
    "CAM" => "Campeche",
    "CHH" => "Chihuahua",
    "CHP" => "Chiapas",
    "CMX" => "Ciudad de México",
    "COA" => "Coahuila",
    "COL" => "Colima",
    "DIF" => "Distrito Federal",
    "DUR" => "Durango",
    "GRO" => "Guerrero",
    "GUA" => "Guanajuato",
    "HID" => "Hidalgo",
    "JAL" => "Jalisco",
    "MEX" => "Estado de México",
    "MIC" => "Michoacán",
    "MOR" => "Morelos",
    "NAY" => "Nayarit",
    "NLE" => "Nuevo León",
    "OAX" => "Oaxaca",
    "PUE" => "Puebla",
    "QUE" => "Querétaro",
    "ROO" => "Quintana Roo",
    "SIN" => "Sinaloa",
    "SLP" => "San Luis Potosí",
    "SON" => "Sonora",
    "TAB" => "Tabasco",
    "TAM" => "Tamaulipas",
    "TLA" => "Tlaxcala",
    "VER" => "Veracruz",
    "YUC" => "Yucatán",
    "ZAC" => "Zacatecas"
  }.freeze

  def self.payment_form_for(method, form)
    method == "PPD" ? "99" : form
  end
end
