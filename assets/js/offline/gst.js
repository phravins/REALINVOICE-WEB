// Reference data and the invoice estimate the offline screens need.
//
// The estimate is a port of RealinvoiceCloud.Gst.Tax.totals/2, worked in paise
// so it rounds where the server does. It is only ever shown as an estimate:
// the server prices the invoice again when it arrives, and its figures are the
// ones the invoice keeps.

// The same canonical names as RealinvoiceCloud.Gst.States: place of supply is
// picked, never typed, because the CGST/SGST-or-IGST decision compares names.
export const STATES = ["Andaman and Nicobar Islands", "Andhra Pradesh", "Arunachal Pradesh",
  "Assam", "Bihar", "Chandigarh", "Chhattisgarh", "Dadra and Nagar Haveli and Daman and Diu",
  "Delhi", "Goa", "Gujarat", "Haryana", "Himachal Pradesh", "Jammu and Kashmir", "Jharkhand",
  "Karnataka", "Kerala", "Ladakh", "Lakshadweep", "Madhya Pradesh", "Maharashtra", "Manipur",
  "Meghalaya", "Mizoram", "Nagaland", "Odisha", "Other Territory", "Puducherry", "Punjab",
  "Rajasthan", "Sikkim", "Tamil Nadu", "Telangana", "Tripura", "Uttar Pradesh", "Uttarakhand",
  "West Bengal"]

// The GST slabs in force, as on the online item form.
export const SLABS = ["0", "0.25", "3", "5", "12", "18", "28"]
export const UNITS = ["Nos", "Pcs", "Box", "Set", "Pack", "Kg", "g", "Ltr", "Mtr", "Sqft", "Hrs", "Day", "Mon", "Yr"]
export const INVOICE_PAYMENT_TYPES = ["Cash", "Card", "UPI", "Credit"]
export const RECEIPT_MODES = ["Cash", "UPI", "Bank", "Cheque", "Card"]
export const VENDOR_PAYMENT_MODES = ["Bank", "UPI", "Cheque", "Cash", "Card"]

const GSTIN = /^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/
export const gstinShapeOk = value => !value || GSTIN.test(value.trim().toUpperCase())

const num = value => {
  const n = Number.parseFloat(value)
  return Number.isFinite(n) ? n : 0
}
// Half away from zero to the paisa, nudged so 1.005 is 1.01 as Decimal has it.
const paise = rupees => Math.round(rupees * 100 + Math.sign(rupees) * 1e-7)

export function priceLine(line) {
  const gross = num(line.qty) * num(line.rate)
  const lineTotal = paise(gross - gross * num(line.discount) / 100)
  const tax = paise((lineTotal / 100) * num(line.tax_rate) / 100)
  return {lineTotal, tax}
}

export function intraState(placeOfSupply, homeState) {
  if (!placeOfSupply) return true
  return placeOfSupply.trim().toLowerCase() === String(homeState || "").trim().toLowerCase()
}

// Every figure in paise.
export function estimate(lines, placeOfSupply, homeState) {
  const priced = lines.map(priceLine)
  const subtotal = priced.reduce((a, l) => a + l.lineTotal, 0)
  const tax = priced.reduce((a, l) => a + l.tax, 0)
  let cgst = 0, sgst = 0, igst = 0
  if (intraState(placeOfSupply, homeState)) {
    cgst = Math.round(tax / 2)
    sgst = tax - cgst
  } else {
    igst = tax
  }
  const exact = subtotal + tax
  const grand = Math.round(exact / 100) * 100
  return {lines: priced, subtotal, cgst, sgst, igst, roundOff: grand - exact, grand}
}

// Indian grouping, like Format.money/1: 1,23,456.00
export function money(value, inPaise = false) {
  const n = inPaise ? value / 100 : num(value)
  const [whole, frac] = Math.abs(n).toFixed(2).split(".")
  const last3 = whole.slice(-3)
  const rest = whole.slice(0, -3).replace(/\B(?=(\d{2})+(?!\d))/g, ",")
  return `${n < 0 ? "-" : ""}₹${rest ? rest + "," : ""}${last3}.${frac}`
}

export const today = () => {
  const d = new Date()
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`
}
