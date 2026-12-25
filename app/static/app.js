"use strict";
const $ = (id) => document.getElementById(id);
const roles = {
  client: "Клиент",
  manager: "Менеджер",
  admin: "Администратор",
  auditor: "Аудитор",
};
const statuses = {
  new: "Новая",
  approved: "Одобрена",
  rejected: "Отклонена",
  active: "Действует",
  overdue: "Просрочен",
  closed: "Погашен",
  client: "Клиентский",
  bank: "Банковский",
};
const operationNames = {
  deposit: "Пополнение",
  transfer: "Перевод",
  loan_disbursement: "Выдача кредита",
  loan_payment: "Погашение",
};
const labels = {
  client_id: "Клиент",
  employee_id: "Менеджер",
  account_id: "Счёт ID",
  account_number: "Номер счёта",
  product_title: "Продукт",
  account_type: "Вид счёта",
  full_name: "ФИО",
  phone: "Телефон",
  birth_date: "Рождение",
  registered_at: "Регистрация",
  opened_at: "Открыт",
  balance: "Остаток",
  product_id: "Продукт ID",
  title: "Продукт",
  application_id: "Заявка",
  amount: "Сумма, ₽",
  term_months: "Срок, мес.",
  status: "Статус",
  created_at: "Дата",
  decided_at: "Решение",
  decided_by: "Сотрудник",
  loan_id: "Договор",
  issue_date: "Дата выдачи",
  total_due: "К оплате, ₽",
  paid: "Оплачено, ₽",
  remaining: "Остаток, ₽",
  unpaid_items: "Не оплачено пунктов",
  payment_no: "Пункт",
  due_date: "Дата платежа",
  amount_due: "План, ₽",
  amount_paid: "Факт, ₽",
  payment_id: "Платёж",
  paid_at: "Оплачено",
  operation_id: "Операция",
  entry_id: "Проводка",
  operation_type: "Вид операции",
  amount_delta: "Изменение, ₽",
  client_name: "Клиент",
  employee_name: "Менеджер",
  contracts: "Договоров",
  principal: "Основной долг, ₽",
  overdue_contracts: "Просрочено",
  overdue_share: "Доля просрочки",
  position: "Место",
  running_total: "Накоплено, ₽",
  month: "Месяц",
  previous_amount: "Прошлый месяц, ₽",
  change_amount: "Изменение, ₽",
  account_count: "Счетов",
  payment_count: "Платежей",
  audit_id: "Запись",
  table_name: "Таблица",
  operation: "Действие",
  row_id: "ID записи",
  changed_at: "Время",
  changed_by: "Субъект",
};
const moneyKeys = new Set([
  "balance",
  "amount",
  "amount_due",
  "amount_paid",
  "paid",
  "total_due",
  "remaining",
  "principal",
  "running_total",
  "previous_amount",
  "change_amount",
  "amount_delta",
]);
const reportNames = {
  contracts: "Договоры и задолженность",
  clients_without_loans: "Клиенты без договоров",
  repeat_borrowers: "Повторные заёмщики",
  unpaid_contracts: "Договоры без платежей",
  portfolio: "Портфель по продуктам",
  employee_rank: "Рейтинг менеджеров",
  payment_running: "Накопительный итог платежей",
  monthly: "Динамика платежей по месяцам",
  cashflow: "Материализованная сводка",
};
let token = sessionStorage.getItem("bank_token") || "";
let user = null,
  registration = false,
  page = null,
  productCache = [];
let offset = 0,
  filters = {},
  loadVersion = 0;
const pageSize = 10;
const today = () => new Date().toLocaleDateString("sv-SE");
const currency = (value) =>
  new Intl.NumberFormat("ru-RU", { style: "currency", currency: "RUB" }).format(
    Number(value),
  );
const element = (tag, text, cls) => {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  if (cls) node.className = cls;
  return node;
};
const button = (text, action, cls = "") => {
  const b = element("button", text, cls);
  b.type = "button";
  b.addEventListener("click", action);
  return b;
};
const canWrite = () => user.role !== "auditor";
const employee = () => ["manager", "admin"].includes(user.role);

async function api(path, method = "GET", data) {
  const headers = {};
  if (token) headers.Authorization = `Bearer ${token}`;
  if (data !== undefined) headers["Content-Type"] = "application/json";
  const response = await fetch(path, {
    method,
    headers,
    body: data === undefined ? undefined : JSON.stringify(data),
  });
  const result = await response.json();
  if (!response.ok) {
    if (response.status === 401 && !path.startsWith("/auth/")) clearSession();
    const detail = Array.isArray(result.detail)
      ? result.detail
          .map((e) => `${e.loc.slice(1).join(".")}: ${e.msg}`)
          .join("\n")
      : result.detail;
    throw new Error(detail || `Ошибка ${response.status}`);
  }
  return result;
}
function showNotice(message, bad = false) {
  const node = $("notice");
  node.hidden = false;
  node.textContent = message;
  node.className = bad ? "notice bad" : "notice";
}
function clearSession() {
  token = "";
  user = null;
  sessionStorage.removeItem("bank_token");
  $("workspace").hidden = true;
  $("login-view").hidden = false;
  if ($("modal").open) $("modal").close();
}
function setRegistration(value) {
  registration = value;
  $("registration-fields").hidden = !value;
  $("registration-fields")
    .querySelectorAll("input")
    .forEach((i) => (i.required = value));
  $("auth-heading").textContent = value
    ? "Регистрация клиента"
    : "Вход в систему";
  $("auth-submit").textContent = value ? "Зарегистрироваться" : "Войти";
  $("auth-toggle").textContent = value
    ? "Уже есть аккаунт? Войти"
    : "Создать учётную запись";
  $("auth-error").hidden = true;
}
$("auth-toggle").addEventListener("click", () =>
  setRegistration(!registration),
);
$("auth-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  const submit = $("auth-submit");
  submit.disabled = true;
  $("auth-error").hidden = true;
  const data = Object.fromEntries(new FormData(event.target));
  try {
    const credentials = { email: data.email, password: data.password };
    if (registration) await api("/auth/register", "POST", data);
    const result = await api("/auth/login", "POST", credentials);
    token = result.token;
    user = result.user;
    sessionStorage.setItem("bank_token", token);
    event.target.reset();
    setRegistration(false);
    await enterWorkspace();
  } catch (error) {
    $("auth-error").textContent = error.message;
    $("auth-error").hidden = false;
  } finally {
    submit.disabled = false;
  }
});
$("logout").addEventListener("click", async () => {
  try {
    await api("/auth/logout", "POST");
  } catch (error) {
    showNotice(error.message, true);
  } finally {
    clearSession();
  }
});
$("modal-close").addEventListener("click", () => $("modal").close());

async function enterWorkspace() {
  $("login-view").hidden = true;
  $("workspace").hidden = false;
  $("user-email").textContent = user.email;
  $("role-name").textContent = roles[user.role];
  $("user-label").textContent = user.client_id
    ? `Клиент № ${user.client_id}`
    : user.employee_id
      ? `Сотрудник № ${user.employee_id}`
      : roles[user.role];
  const pages = {
    accounts: "Счета",
    applications: "Кредитные заявки",
    loans: "Кредитные договоры",
    products: "Продукты",
  };
  if (user.role !== "client") {
    pages.clients = "Клиенты";
    pages.reports = "Отчёты";
  }
  if (["admin", "auditor"].includes(user.role)) pages.audit = "Аудит";
  if (user.role === "admin") pages.maintenance = "Обслуживание";
  $("navigation").replaceChildren(
    ...Object.entries(pages).map(([id, title]) => {
      const b = button(title, () => navigate(id, title));
      b.dataset.page = id;
      return b;
    }),
  );
  await navigate(
    user.role === "manager"
      ? "applications"
      : user.role === "auditor"
        ? "reports"
        : "accounts",
    pages[
      user.role === "manager"
        ? "applications"
        : user.role === "auditor"
          ? "reports"
          : "accounts"
    ],
  );
}
async function navigate(id, title) {
  page = id;
  offset = 0;
  filters = {};
  $("page-title").textContent = title;
  $("notice").hidden = true;
  $("navigation")
    .querySelectorAll("button")
    .forEach((b) => b.classList.toggle("active", b.dataset.page === id));
  await render();
}
function panel(title) {
  const p = element("section", undefined, "panel");
  if (title) p.append(element("h2", title));
  return p;
}
function field(name, title, type = "text", options = {}) {
  const label = element("label", title);
  let input;
  if (type === "select") {
    input = element("select");
    for (const [v, t] of options.choices || []) {
      const o = element("option", t);
      o.value = v;
      input.append(o);
    }
  } else {
    input = element("input");
    input.type = type;
    if (options.min !== undefined) input.min = options.min;
    if (options.max !== undefined) input.max = options.max;
    if (options.step) input.step = options.step;
    if (options.placeholder) input.placeholder = options.placeholder;
  }
  input.name = name;
  if (
    options.value !== undefined &&
    (type !== "select" ||
      [...input.options].some((o) => o.value === String(options.value)))
  )
    input.value = options.value;
  input.required = options.required !== false;
  if (options.readonly) input.readOnly = true;
  label.append(input);
  return label;
}
function displayValue(key, value) {
  if (value === null || value === undefined) return "—";
  if (key === "status" || key === "account_type")
    return statuses[value] || value;
  if (key === "operation_type") return operationNames[value] || value;
  if (moneyKeys.has(key)) return currency(value);
  if (key === "overdue_share") return `${(Number(value) * 100).toFixed(2)} %`;
  if (typeof value === "object") return JSON.stringify(value);
  if (typeof value === "string" && /^\d{4}-\d{2}-\d{2}T/.test(value))
    return new Date(value).toLocaleString("ru-RU");
  return String(value);
}
function table(rows, columns, actions) {
  if (!rows.length) return element("p", "Записей пока нет", "empty");
  const wrap = element("div", undefined, "table-wrap"),
    t = element("table"),
    head = element("thead"),
    hr = element("tr");
  columns.forEach((k) => hr.append(element("th", labels[k] || k)));
  if (actions) hr.append(element("th", "Действия", "actions-header"));
  head.append(hr);
  t.append(head);
  const body = element("tbody");
  for (const row of rows) {
    const tr = element("tr");
    for (const key of columns) {
      const cell = element(
        "td",
        displayValue(key, row[key]),
        moneyKeys.has(key) ? "number money" : "",
      );
      if (key === "status") {
        cell.replaceChildren(
          element(
            "span",
            displayValue(key, row[key]),
            `status-pill ${["overdue", "new"].includes(row[key]) ? "warn" : row[key] === "rejected" ? "bad" : ""}`,
          ),
        );
        if (row.status === "rejected")
          cell.append(
            " ",
            button("Причина", () =>
              openModal(
                `Причина отказа по заявке № ${row.application_id}`,
                element("p", row.rejection_reason || "Причина не указана"),
              ),
            ),
          );
      }
      if (key === "amount_delta")
        cell.classList.add(Number(row[key]) > 0 ? "positive" : "negative");
      tr.append(cell);
    }
    if (actions) {
      const c = element("td", undefined, "actions-cell");
      c.append(...actions(row));
      tr.append(c);
    }
    body.append(tr);
  }
  t.append(body);
  wrap.append(t);
  return wrap;
}
function openModal(title, content, wide = false) {
  $("modal-title").textContent = title;
  $("modal-content").replaceChildren(content);
  $("modal").classList.toggle("wide-dialog", wide);
  if (!$("modal").open) $("modal").showModal();
}
function formModal(title, fields, onSubmit, success) {
  const form = element("form"),
    error = element("p", undefined, "error");
  error.hidden = true;
  form.append(...fields, error);
  const controls = element("div", undefined, "modal-actions"),
    submit = element("button", "Выполнить", "primary");
  submit.type = "submit";
  controls.append(
    button("Отмена", () => $("modal").close()),
    submit,
  );
  form.append(controls);
  form.addEventListener("submit", async (e) => {
    e.preventDefault();
    submit.disabled = true;
    error.hidden = true;
    try {
      const result = await onSubmit(Object.fromEntries(new FormData(form)));
      $("modal").close();
      showNotice(
        typeof success === "function"
          ? success(result)
          : success || "Операция выполнена",
      );
      await render();
    } catch (err) {
      error.textContent = err.message;
      error.hidden = false;
    } finally {
      submit.disabled = false;
    }
  });
  openModal(title, form);
}
function confirmAction(title, text, action) {
  const content = element("div");
  content.append(element("p", text), element("br"));
  const controls = element("div", undefined, "modal-actions");
  const ok = button("Удалить", async () => {
    ok.disabled = true;
    try {
      await action();
      $("modal").close();
      showNotice("Запись удалена");
      await render();
    } catch (err) {
      content.append(element("p", err.message, "error"));
      ok.disabled = false;
    }
  });
  controls.append(
    button("Отмена", () => $("modal").close()),
    ok,
  );
  content.append(controls);
  openModal(title, content);
}
async function safe(action) {
  try {
    await action();
  } catch (err) {
    showNotice(err.message, true);
  }
}
function paging(rows) {
  const p = element("div", undefined, "pagination");
  const prev = button("←", async () => {
    offset = Math.max(0, offset - pageSize);
    await render();
  });
  prev.disabled = offset === 0;
  const next = button("→", async () => {
    offset += pageSize;
    await render();
  });
  next.disabled = rows.length < pageSize;
  p.append(prev, element("span", `Страница ${offset / pageSize + 1}`), next);
  return p;
}
function queryPath(base) {
  const params = new URLSearchParams({ limit: pageSize, offset });
  for (const [k, v] of Object.entries(filters)) {
    if (v !== "" && v !== undefined) params.set(k, v);
  }
  return `${base}?${params}`;
}
function filterForm(spec) {
  const form = element("form", undefined, "filters");
  for (const [key, title, choices] of spec) {
    form.append(
      field(key, title, choices ? "select" : "text", {
        choices,
        value: filters[key] ?? "",
        required: false,
      }),
    );
  }
  const apply = element("button", "Применить");
  apply.type = "submit";
  form.append(
    apply,
    button("Сброс", async () => {
      filters = {};
      offset = 0;
      await render();
    }),
  );
  form.addEventListener("submit", async (e) => {
    e.preventDefault();
    filters = Object.fromEntries(new FormData(form));
    offset = 0;
    await render();
  });
  return form;
}
const orderChoices = [
  ["asc", "По возрастанию"],
  ["desc", "По убыванию"],
];
const statusApplications = [
  ["", "Все"],
  ["new", "Новые"],
  ["approved", "Одобренные"],
  ["rejected", "Отклонённые"],
];
const statusLoans = [
  ["", "Все"],
  ["active", "Действующие"],
  ["overdue", "Просроченные"],
  ["closed", "Погашенные"],
];
async function products() {
  productCache = await api("/products");
  return productCache;
}
async function ownAccounts(clientId) {
  return (await api(`/accounts?client_id=${clientId}&limit=100`)).filter(
    (a) => a.account_type === "client",
  );
}
function clientIdField() {
  return field("client_id", "ID клиента", "number", {
    value: user.client_id || "",
    min: 1,
    readonly: user.role === "client",
  });
}

function accountCreate() {
  formModal(
    "Открыть счёт",
    [
      clientIdField(),
    ],
    (d) => api("/accounts", "POST", d),
    (r) => `Открыт счёт № ${r.account_id}`,
  );
}
function deposit(row) {
  formModal(
    "Пополнение счёта",
    [
      field("amount", "Сумма, ₽", "number", { min: 0.01, step: 0.01 }),
    ],
    (d) => api(`/accounts/${row.account_id}/deposits`, "POST", d),
    (r) => `Пополнение выполнено. Операция № ${r.operation_id}`,
  );
}
function transfer(row) {
  formModal(
    "Перевод средств",
    [
      field("from_account", "Счёт отправителя (ID)", "number", {
        value: row.account_id,
        readonly: true,
      }),
      field("to_account", "Счёт получателя (ID)", "number", { min: 1 }),
      field("amount", "Сумма, ₽", "number", { min: 0.01, step: 0.01 }),
    ],
    (d) => api("/transfers", "POST", d),
    (r) => `Перевод выполнен. Операция № ${r.operation_id}`,
  );
}
async function history(row) {
  const rows = await api(`/accounts/${row.account_id}/history?limit=100`);
  const p = element("div");
  p.append(
    element(
      "p",
      `Номер ${row.account_number} · Остаток ${currency(row.balance)}`,
      "hint",
    ),
    table(rows, [
      "entry_id",
      "operation_id",
      "operation_type",
      "created_at",
      "amount_delta",
    ]),
  );
  openModal(`Проводки счёта № ${row.account_id}`, p, true);
}
async function renderAccounts() {
  const rows = await api(queryPath("/accounts")),
    p = panel("Счета");
  if (canWrite()) {
    const a = element("div", undefined, "actions");
    a.append(button("+ Открыть счёт", accountCreate, "primary"));
    p.append(a);
  }
  p.append(
    filterForm([
      ["q", "Номер счёта"],
      ...(user.role !== "client" ? [["client_id", "ID клиента"]] : []),
      [
        "sort",
        "Сортировка",
        [
          ["account_id", "ID"],
          ["balance", "Остаток"],
          ["opened_at", "Дата"],
        ],
      ],
      ["direction", "Порядок", orderChoices],
    ]),
  );
  p.append(
    table(
      rows,
      [
        "account_id",
        "account_number",
        "account_type",
        "client_id",
        "balance",
        "opened_at",
      ],
      (row) => {
        const a = [button("История", () => safe(() => history(row)))];
        if (canWrite() && row.account_type === "client")
          a.push(
            button("Пополнить", () => deposit(row)),
            button("Перевести", () => transfer(row)),
          );
        if (employee() && row.account_type === "client")
          a.push(
            button("Номер", () =>
              formModal(
                "Изменить номер счёта",
                [
                  field("account_number", "Номер", "text", {
                    value: row.account_number,
                  }),
                ],
                (d) => api(`/accounts/${row.account_id}`, "PATCH", d),
                "Номер обновлён",
              ),
            ),
          );
        if (user.role === "admin" && row.account_type === "client")
          a.push(
            button("Удалить", () =>
              confirmAction("Удаление счёта", "Удалить этот пустой счёт?", () =>
                api(`/accounts/${row.account_id}`, "DELETE"),
              ),
            ),
          );
        return a;
      },
    ),
    paging(rows),
  );
  if (user.role === "client" && offset === 0 && !filters.q) {
    const summary = element("div", undefined, "summary");
    for (const row of rows) {
      const c = element("div", undefined, "metric");
      c.append(
        element("p", `Счёт ${row.account_number}`),
        element("strong", currency(row.balance)),
      );
      summary.append(c);
    }
    if (rows.length) {
      const root = element("div");
      root.append(summary, p);
      return root;
    }
  }
  return p;
}
async function applicationCreate() {
  const ps = await products();
  const fields = [clientIdField()];
  if (user.role === "client") {
    const accounts = await ownAccounts(user.client_id);
    if (!accounts.length) throw new Error("Сначала откройте счёт");
    fields.push(
      field("account_id", "Счёт зачисления", "select", {
        choices: accounts.map((a) => [
          a.account_id,
          `${a.account_number} (ID ${a.account_id})`,
        ]),
      }),
    );
  } else
    fields.push(
      field("account_id", "ID счёта зачисления (не номер счёта)", "number", {
        min: 1,
        max: 2147483647,
      }),
    );
  fields.push(
    field("product_id", "Продукт", "select", {
      choices: ps.map((p) => [
        p.product_id,
        `${p.title} · ${p.min_term_months}–${p.max_term_months} мес.`,
      ]),
    }),
    field("amount", "Сумма кредита, ₽", "number", { min: 0.01, step: 0.01 }),
    field("term_months", "Срок, месяцев", "number", {
      min: 6,
      max: 300,
      value: 12,
    }),
  );
  formModal(
    "Новая кредитная заявка",
    fields,
    (d) => api("/applications", "POST", d),
    (r) => `Заявка № ${r.application_id} создана`,
  );
}
async function decide(row) {
  const ps = await products();
  const prod = ps.find((p) => p.product_id === row.product_id);
  const proposed =
    prod?.product_type === "installment"
      ? 0
      : prod?.product_type === "mortgage"
        ? 10
        : 18;
  // подсказка причины отказа по просроченным договорам клиента
  const overdue = await api(`/loans?client_id=${row.client_id}&status=overdue`);
  const suggestion = overdue
    .map((l) => {
      const title = ps.find((p) => p.product_id === l.product_id)?.title;
      return `Просрочка по договору № ${l.loan_id} (${title}): выдано ${currency(l.amount)}, остаток долга ${currency(l.remaining)}`;
    })
    .join("; ")
    .slice(0, 500);
  formModal(
    `Решение по заявке № ${row.application_id}`,
    [
      field("approve", "Решение", "select", {
        choices: [
          [
            "true",
            {
              mortgage: "Одобрить и выдать ипотеку",
              installment: "Одобрить рассрочку",
            }[prod?.product_type] || "Одобрить и выдать кредит",
          ],
          ["false", "Отказать"],
        ],
      }),
      field("employee_id", "ID менеджера", "number", {
        value: user.employee_id || 1,
        min: 1,
        readonly: user.role === "manager",
      }),
      field("rate", `Годовая ставка, % (не больше ${Number(prod?.max_rate ?? 40)})`, "number", {
        min: 0,
        max: prod?.max_rate ?? 40,
        step: 0.01,
        value: proposed,
      }),
      field("reason", "Причина отказа (заполняется при отказе)", "text", {
        value: suggestion,
        required: false,
      }),
    ],
    (d) =>
      api(`/applications/${row.application_id}/decision`, "POST", {
        ...d,
        approve: d.approve === "true",
      }),
    (r) =>
      r.loan_id
        ? `Договор № ${r.loan_id} оформлен, график и проводки созданы`
        : "Заявка отклонена",
  );
}
async function renderApplications() {
  const ps = await products();
  const rows = (await api(queryPath("/applications"))).map((r) => ({
      ...r,
      product_title: ps.find((x) => x.product_id === r.product_id)?.title,
    })),
    p = panel("Кредитные заявки");
  if (canWrite()) {
    const a = element("div", undefined, "actions");
    a.append(
      button("+ Подать заявку", () => safe(applicationCreate), "primary"),
    );
    p.append(a);
  }
  p.append(
    filterForm([
      ["status", "Статус", statusApplications],
      ...(user.role !== "client" ? [["client_id", "ID клиента"]] : []),
      [
        "sort",
        "Сортировка",
        [
          ["application_id", "Номер"],
          ["created_at", "Дата"],
          ["amount", "Сумма"],
        ],
      ],
      ["direction", "Порядок", orderChoices],
    ]),
    table(
      rows,
      [
        "application_id",
        "client_id",
        "product_title",
        "account_id",
        "amount",
        "term_months",
        "status",
        "created_at",
      ],
      (row) => {
        if (row.status !== "new" || !canWrite()) return [];
        const a = [
          button("Править", () =>
            formModal(
              "Изменить заявку",
              [
                field("amount", "Сумма, ₽", "number", {
                  min: 0.01,
                  step: 0.01,
                  value: row.amount,
                }),
                field("term_months", "Срок, мес.", "number", {
                  min: 6,
                  max: 300,
                  value: row.term_months,
                }),
              ],
              (d) => api(`/applications/${row.application_id}`, "PATCH", d),
              "Заявка обновлена",
            ),
          ),
          button("Удалить", () =>
            confirmAction("Удаление заявки", "Удалить новую заявку?", () =>
              api(`/applications/${row.application_id}`, "DELETE"),
            ),
          ),
        ];
        if (employee())
          a.unshift(
            button("Решение", () => safe(() => decide(row)), "primary"),
          );
        return a;
      },
    ),
    paging(rows),
  );
  return p;
}
function pay(row, advance = false) {
  formModal(
    advance ? "Авансовое погашение" : "Очередной платёж",
    [
      field("amount", "Сумма, ₽", "number", { min: 0.01, step: 0.01 }),
    ],
    (d) =>
      api(
        `/loans/${row.loan_id}/${advance ? "advance" : "payments"}`,
        "POST",
        d,
      ),
    "Платёж проведён. Остаток и история обновлены.",
  );
}
async function loanDetails(row) {
  const [schedule, payments] = await Promise.all([
    api(`/loans/${row.loan_id}/schedule`),
    api(`/loans/${row.loan_id}/payments?limit=100`),
  ]);
  const p = element("div"),
    s = element("div", undefined, "summary");
  for (const [title, key] of [
    ["К оплате", "total_due"],
    ["Погашено", "paid"],
    ["Остаток", "remaining"],
  ]) {
    const card = element("div", undefined, "metric");
    card.append(element("p", title), element("strong", currency(row[key])));
    s.append(card);
  }
  const a = element("div", undefined, "actions");
  if (canWrite() && row.status !== "closed")
    a.append(
      button("Погасить пункт", () => pay(row), "primary"),
      button("Авансовое погашение", () => pay(row, true)),
    );
  p.append(
    s,
    a,
    element("h3", "График платежей"),
    table(schedule, [
      "payment_no",
      "due_date",
      "amount_due",
      "paid",
      "remaining",
    ]),
    element("br"),
    element("h3", "Фактические платежи"),
    table(payments, [
      "payment_id",
      "payment_no",
      "paid_at",
      "amount",
      "operation_id",
    ]),
  );
  openModal(`Договор № ${row.loan_id}`, p, true);
}
async function renderLoans() {
  const rows = await api(queryPath("/loans")),
    p = panel("Кредитные договоры");
  p.append(
    filterForm([
      ["status", "Статус", statusLoans],
      ...(user.role !== "client" ? [["client_id", "ID клиента"]] : []),
      [
        "sort",
        "Сортировка",
        [
          ["loan_id", "Номер"],
          ["issue_date", "Дата"],
          ["remaining", "Остаток"],
          ["amount", "Сумма"],
        ],
      ],
      ["direction", "Порядок", orderChoices],
    ]),
    table(
      rows,
      [
        "loan_id",
        ...(user.role !== "client" ? ["client_id"] : []),
        "product_id",
        "amount",
        "total_due",
        "paid",
        "remaining",
        "status",
        "issue_date",
      ],
      (row) => {
        const a = [
          button("График и платежи", () => safe(() => loanDetails(row))),
        ];
        if (canWrite() && row.status !== "closed")
          a.push(button("Платёж", () => pay(row), "primary"));
        return a;
      },
    ),
    paging(rows),
  );
  return p;
}
async function renderProducts() {
  const rows = await products(),
    p = panel("Кредитные продукты"),
    grid = element("div", undefined, "product-grid");
  for (const r of rows) {
    const c = element("div", undefined, "product");
    c.append(
      element("h3", r.title),
      element("strong", `до ${r.max_rate ?? "—"}% годовых`),
      element(
        "p",
        `Срок ${r.min_term_months}–${r.max_term_months} мес. · Возраст от ${r.min_age} лет`,
      ),
    );
    grid.append(c);
  }
  p.append(grid);
  return p;
}
function createClient() {
  formModal(
    "Новый клиент",
    [
      field("full_name", "ФИО"),
      field("passport", "Паспорт (серия и номер)"),
      field("phone", "Телефон", "tel"),
      field("birth_date", "Дата рождения", "date"),
    ],
    (d) => api("/clients", "POST", d),
    (r) => `Создан клиент № ${r.client_id}`,
  );
}
async function renderClients() {
  const rows = await api(queryPath("/clients")),
    p = panel("Клиенты");
  if (employee()) {
    const a = element("div", undefined, "actions");
    a.append(button("+ Добавить клиента", createClient, "primary"));
    p.append(a);
  }
  p.append(
    filterForm([
      ["q", "Поиск по ФИО"],
      [
        "sort",
        "Сортировка",
        [
          ["client_id", "ID"],
          ["full_name", "ФИО"],
        ],
      ],
      ["direction", "Порядок", orderChoices],
    ]),
    table(
      rows,
      ["client_id", "full_name", "phone", "birth_date", "registered_at"],
      (r) => {
        const a = [];
        if (employee())
          a.push(
            button("Править", () =>
              formModal(
                "Данные клиента",
                [
                  field("full_name", "ФИО", "text", { value: r.full_name }),
                  field("phone", "Телефон", "tel", { value: r.phone || "" }),
                ],
                (d) => api(`/clients/${r.client_id}`, "PATCH", d),
                "Данные обновлены",
              ),
            ),
          );
        if (user.role === "admin")
          a.push(
            button("Удалить", () =>
              confirmAction(
                "Удаление клиента",
                "Удалить клиента без связанных записей?",
                () => api(`/clients/${r.client_id}`, "DELETE"),
              ),
            ),
          );
        return a;
      },
    ),
    paging(rows),
  );
  return p;
}
async function renderReports() {
  const p = panel("Аналитические отчёты"),
    controls = element("div", undefined, "inline-controls");
  const selected = filters.report || "portfolio",
    dateValue = filters.on || today();
  const sel = element("select");
  for (const [id, title] of Object.entries(reportNames)) {
    const opt = element("option", title);
    opt.value = id;
    sel.append(opt);
  }
  sel.value = selected;
  sel.setAttribute("aria-label", "Отчёт");
  const dateInput = element("input");
  dateInput.type = "date";
  dateInput.value = dateValue;
  dateInput.setAttribute("aria-label", "Отчётная дата");
  controls.append(
    sel,
    dateInput,
    button(
      "Показать",
      async () => {
        filters = { report: sel.value, on: dateInput.value };
        offset = 0;
        await render();
      },
      "primary",
    ),
  );
  if (user.role === "admin")
    controls.append(
      button("Обновить сводку", () =>
        safe(async () => {
          await api("/reports/refresh", "POST");
          showNotice("Материализованное представление обновлено");
          await render();
        }),
      ),
    );
  p.append(
    controls,
    element(
      "p",
      selected === "cashflow"
        ? "Агрегированная сумма платежей по месяцу и продукту из MATERIALIZED VIEW."
        : "Дата применяется в отчётах портфеля и месячной динамики.",
      "hint",
    ),
  );
  const url =
    selected === "cashflow"
      ? "/reports/materialized/cashflow"
      : `/reports/${selected}`;
  const rows = await api(
    `${url}?on=${encodeURIComponent(dateValue)}&limit=${pageSize}&offset=${offset}`,
  );
  p.append(table(rows, rows.length ? Object.keys(rows[0]) : []), paging(rows));
  return p;
}
async function renderAudit() {
  const p = panel("Журнал изменений"),
    rows = await api(`/audit?limit=${pageSize}&offset=${offset}`);
  p.append(
    table(
      rows,
      [
        "audit_id",
        "table_name",
        "operation",
        "row_id",
        "changed_at",
        "changed_by",
      ],
      (row) => [
        button("Данные", () => {
          const c = element("div");
          c.append(
            element("h3", "До изменения"),
            element("pre", JSON.stringify(row.old_data, null, 2)),
            element("h3", "После изменения"),
            element("pre", JSON.stringify(row.new_data, null, 2)),
          );
          openModal(`Аудит № ${row.audit_id}`, c, true);
        }),
      ],
    ),
    paging(rows),
  );
  return p;
}
async function renderMaintenance() {
  const p = panel("Дневная обработка");
  p.append(
    element(
      "p",
      "Выполняет доступные платежи по графику, обновляет состояния договоров и начисляет пени на выбранную дату.",
      "hint",
    ),
    button(
      "Выполнить обработку",
      () =>
        formModal(
          "Дневная обработка",
          [field("on", "Дата обработки", "date", { value: today() })],
          (d) => api(`/maintenance/daily?on=${d.on}`, "POST"),
          (r) =>
            `Платежей: ${r.payments}. Просрочка: ${r.overdue}. Пеней: ${r.penalties}. Ошибок: ${r.failed_loans}.`,
        ),
      "primary",
    ),
  );
  return p;
}
const renderers = {
  accounts: renderAccounts,
  applications: renderApplications,
  loans: renderLoans,
  products: renderProducts,
  clients: renderClients,
  reports: renderReports,
  audit: renderAudit,
  maintenance: renderMaintenance,
};
async function render() {
  const requested = ++loadVersion;
  try {
    const content = await renderers[page]();
    if (requested === loadVersion && user)
      $("content").replaceChildren(content);
  } catch (error) {
    if (requested === loadVersion && user)
      $("content").replaceChildren(element("p", error.message, "error"));
  }
}
(async () => {
  try {
    await api("/health");
    $("health-status").textContent = "База подключена";
  } catch {
    $("health-status").textContent = "База недоступна";
    $("health-status").classList.add("bad");
  }
  if (token) {
    try {
      user = await api("/auth/me");
      await enterWorkspace();
    } catch {
      clearSession();
    }
  }
})();
