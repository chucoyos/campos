import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = [
    "client", "criterion", "options", "notice", "mbl", "mblOption", "mblList", "sort",
    "preferredContainerOption", "noSelection", "summary", "summaryList", "objectiveStatus", "objectiveIcon", "objectiveText",
    "quantity", "quantityInput", "packaging", "weight", "weightInput"
  ]
  static values = { optionsUrl: String, loadError: String, cleared: String }

  connect() {
    this.filterContainers()
    this.toggleCriterion()
  }

  disconnect() {
    this.optionsRequest?.abort()
  }

  clientInput() {
    if (this.hasClientTarget && this.clientTarget.value === "") this.clearOptions()
  }

  async changeClient() {
    this.clearOptions()
    const clientId = this.clientTarget.value
    if (!clientId) return

    const request = new AbortController()
    this.optionsRequest = request
    const url = new URL(this.optionsUrlValue, window.location.origin)
    url.searchParams.set("client_id", clientId)
    try {
      const response = await fetch(url, { signal: request.signal, headers: { Accept: "text/html" } })
      if (!response.ok || response.redirected) throw new Error(`HTTP ${response.status}`)
      const html = await response.text()
      if (request.signal.aborted) return
      this.optionsTarget.innerHTML = html
      this.filterContainers()
    } catch (error) {
      if (error.name === "AbortError") return
      console.error("No se pudieron cargar los MBL", error)
      this.noticeTarget.textContent = this.loadErrorValue
    }
  }

  clearOptions() {
    this.optionsRequest?.abort()
    this.optionsTarget.replaceChildren()
    this.noticeTarget.textContent = ""
  }

  filterContainers() {
    const selected = new Set(this.mblTargets.filter((input) => input.checked).map((input) => input.value))
    let cleared = false
    this.preferredContainerOptionTargets.forEach((option) => {
      const checkbox = option.querySelector("input")
      const hidden = !selected.has(checkbox.dataset.mblId)
      option.hidden = hidden
      checkbox.disabled = hidden
      if (hidden && checkbox.checked) {
        checkbox.checked = false
        cleared = true
      }
    })
    if (this.hasNoSelectionTarget) this.noSelectionTarget.hidden = selected.size > 0
    if (cleared && this.hasNoticeTarget) this.noticeTarget.textContent = this.clearedValue
    this.updateSummary()
  }

  updateSummary() {
    if (!this.hasSummaryTarget) return

    this.objectiveStatusTarget.hidden = true
    delete this.objectiveStatusTarget.dataset.state
    const selected = this.preferredContainerOptionTargets
      .map((option) => option.querySelector("input"))
      .filter((input) => input.checked && !input.disabled)
    this.summaryTarget.hidden = selected.length === 0
    this.summaryListTarget.replaceChildren()
    if (selected.length === 0) return

    const packagings = new Map()
    let weight = 0n
    let unknown = 0n
    let hasWeight = false
    selected.forEach((input) => {
      JSON.parse(input.dataset.inventory).forEach((row) => {
        const packaging = packagings.get(row.id) || { name: row.name, code: row.code, units: 0n }
        packaging.units += BigInt(row.units)
        packagings.set(row.id, packaging)
        unknown += BigInt(row.unknown)
        if (row.weight !== null) {
          weight += BigInt(row.weight)
          hasWeight = true
        }
      })
    })

    if (packagings.size === 0) {
      this.appendSummary(this.summaryTarget.dataset.empty, null, "empty")
      this.updateObjective(weight, unknown, hasWeight, packagings)
      return
    }

    const labels = this.summaryTarget.dataset
    const number = new Intl.NumberFormat("es", { useGrouping: false })
    Array.from(packagings.values())
      .sort((a, b) => a.name.localeCompare(b.name) || a.code.localeCompare(b.code))
      .forEach((packaging) => {
        const unit = packaging.units === 1n ? labels.unitOne : labels.unitOther
        this.appendSummary(`${packaging.name} (${packaging.code})`, `${number.format(packaging.units)} ${unit}`)
      })
    const kilograms = `${number.format(weight / 1000n)},${String(weight % 1000n).padStart(3, "0")} kg`
    this.appendSummary(labels.weightLabel, hasWeight ? kilograms : labels.noWeight, "weight")
    if (unknown > 0n) {
      this.appendSummary(`${number.format(unknown)} ${unknown === 1n ? labels.unknownOne : labels.unknownOther}`, null, "unknown")
    }
    this.updateObjective(weight, unknown, hasWeight, packagings)
  }

  updateObjective(weight, unknown, hasWeight, packagings) {
    const byWeight = this.criterionTarget.value === "weight"
    const goal = this.objectiveValue(byWeight ? this.weightInputTarget : this.quantityInputTarget, byWeight ? 3 : 0)
    if (goal === null) return
    if (byWeight && packagings.size === 0) return
    if (!byWeight && !this.packagingTarget.value) return

    const selected = byWeight ? weight : packagings.get(this.packagingTarget.value)?.units || 0n
    const state = byWeight && (unknown > 0n || !hasWeight) ? "incomplete" : selected < goal ? "below" : selected > goal ? "above" : "equal"
    const styles = {
      below: [ "bg-amber-50 text-amber-900 border-amber-200", "hourglass_top" ],
      equal: [ "bg-emerald-50 text-emerald-900 border-emerald-200", "check_circle" ],
      above: [ "bg-red-50 text-red-900 border-red-200", "warning" ],
      incomplete: [ "bg-slate-100 text-slate-800 border-slate-300", "help" ]
    }
    const labels = this.summaryTarget.dataset
    const messages = byWeight
      ? { below: labels.objectiveBelow, equal: labels.objectiveEqual, above: labels.objectiveAbove, incomplete: labels.objectiveIncomplete }
      : { below: labels.quantityBelow, equal: labels.quantityEqual, above: labels.quantityAbove }
    this.objectiveStatusTarget.className = `mx-4 mb-4 flex items-start gap-2 rounded-xl border p-3 text-sm font-semibold sm:mx-5 ${styles[state][0]}`
    this.objectiveStatusTarget.dataset.state = state
    this.objectiveIconTarget.textContent = styles[state][1]
    this.objectiveTextTarget.textContent = messages[state]
    this.objectiveStatusTarget.hidden = false
  }

  objectiveValue(input, precision) {
    if (!input.validity.valid || input.value.length > 400) return null
    const match = input.value.match(/^(\d+(?:\.\d*)?|\.\d+)(?:e([+-]?\d+))?$/i)
    if (!match) return null

    const [ integer, fraction = "" ] = match[1].split(".")
    const scale = precision + Number(match[2] || 0) - fraction.length
    if (!Number.isInteger(scale) || Math.abs(scale) > 400) return null
    const digits = BigInt(`${integer || "0"}${fraction}`)
    if (scale >= 0) return digits * 10n ** BigInt(scale)
    const divisor = 10n ** BigInt(-scale)
    return digits % divisor === 0n ? digits / divisor : null
  }

  appendSummary(label, value = null, kind = "item") {
    const item = document.createElement("li")
    item.dataset.summaryKind = kind
    if (value === null) {
      item.className = kind === "unknown"
        ? "mt-2 rounded-lg bg-amber-50 px-3 py-2 font-medium text-amber-900"
        : "py-2 text-slate-600"
      item.textContent = label
    } else {
      item.className = kind === "weight"
        ? "mt-3 flex flex-wrap items-baseline justify-between gap-x-3 gap-y-1 border-t border-dashed border-slate-300 pt-3"
        : "flex flex-wrap items-baseline justify-between gap-x-3 gap-y-1 py-1"
      const description = document.createElement("span")
      description.className = "min-w-0 break-words text-slate-600"
      description.textContent = `${label}${kind === "weight" ? ":" : " ·"}`
      const amount = document.createElement("strong")
      amount.className = kind === "weight" ? "ml-auto text-right text-base font-semibold text-sky-900" : "ml-auto text-right font-semibold text-slate-900"
      amount.textContent = value
      item.append(description, amount)
    }
    this.summaryListTarget.append(item)
  }

  sortMbls() {
    const byBalance = this.sortTarget.value === "balance"
    const options = this.mblOptionTargets.sort((a, b) => {
      const date = a.dataset.date.localeCompare(b.dataset.date)
      const balance = Number(a.dataset.balance) - Number(b.dataset.balance)
      return (byBalance ? balance || date : date || balance) ||
        Number(a.dataset.created) - Number(b.dataset.created) || Number(a.dataset.id) - Number(b.dataset.id)
    })
    this.mblListTarget.append(...options)
  }

  toggleCriterion() {
    if (!this.hasCriterionTarget) return
    const quantity = this.criterionTarget.value === "quantity"
    this.setField(this.quantityTarget, this.quantityInputTarget, quantity)
    this.setField(this.weightTarget, this.weightInputTarget, !quantity)
    this.updateSummary()
  }

  setField(wrapper, input, visible) {
    wrapper.hidden = !visible
    input.disabled = !visible
  }
}
