module ApplicationHelper
  def material_icon(name, classes: nil)
    tag.span(name, class: [ "material-symbols-outlined", classes ], aria: { hidden: true })
  end

  def imo_badge(record)
    return unless record.imo?

    tag.span(class: "inline-flex items-center gap-1 rounded-lg bg-amber-100 px-2 py-1 text-xs font-semibold text-amber-900") do
      safe_join([ material_icon("warning", classes: "!text-base"), t("imo.badge") ], " ")
    end
  end

  # Ruta del listado sin el filtro indicado; solo conserva filtros conocidos y per_page.
  def filter_removal_path(removed_name)
    kept = filter_fields.filter_map do |field|
      name = field[:name]
      if field[:allow_blank]
        [ name, name == removed_name ? "" : params.fetch(name, field[:default]).to_s ]
      elsif name != removed_name && params[name].present?
        [ name, params[name].to_s ]
      end
    end.to_h
    kept["per_page"] = per_page.to_s if params[:per_page].present?
    url_for(kept.merge(only_path: true))
  end

  def nav_link_classes(active)
    base = "flex min-h-12 items-center gap-2 rounded-2xl px-4 text-sm font-medium transition-colors"
    state = active ? "bg-indigo-50 text-indigo-700" : "text-slate-600 hover:bg-slate-100"
    "#{base} #{state}"
  end
end
