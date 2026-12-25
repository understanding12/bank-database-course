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
  product_title: "Тип кредита",
  account_type: "Вид счёта",
  full_name: "ФИО",
  first_name: "Имя",
  last_name: "Фамилия",
  middle_name: "Отчество",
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
  past_due: "Просрочено, ₽",
  unpaid_items: "Не оплачено пунктов",
  payment_no: "Пункт",
  due_date: "Дата платежа",
  amount_due: "План, ₽",
  amount_paid: "Факт, ₽",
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
  "past_due",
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
          .map((e) => {
            const name = e.loc.at(-1);
            if (name === "last_name") return "Укажите фамилию.";
            if (name === "first_name") return "Укажите имя.";
            if (name === "phone") return "Телефон: +7 или 8 и ещё 10 цифр.";
            if (name === "client_id")
              return "ID клиента должен быть целым положительным числом.";
            if (name === "account_id")
              return "Выберите счёт клиента из списка.";
            if (name === "amount")
              return "Проверьте сумму: она должна быть положительной и содержать не более двух знаков после запятой.";
            if (name === "term_months")
              return "Проверьте срок кредита в месяцах.";
            return `${labels[name] || name}: ${e.msg}`;
          })
          .join("\n")
      : result.detail;
    const error = new Error(detail || `Ошибка ${response.status}`);
    error.status = response.status;
    throw error;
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
    .forEach((i) => (i.required = value && i.name !== "middle_name"));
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
async function navigate(id, title, initialFilters = {}) {
  page = id;
  offset = 0;
  filters = initialFilters;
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
    if (type === "tel") {
      input.pattern = "(\\+7|8)[0-9]{10}";
      input.title = "Введите +7 и 10 цифр или 8 и 10 цифр";
      input.placeholder = "+79991234567";
    }
    if (options.min !== undefined) input.min = options.min;
    if (options.max !== undefined) input.max = options.max;
    if (options.step) input.step = options.step;
    if (options.maxLength) input.maxLength = options.maxLength;
    if (options.minLength) input.minLength = options.minLength;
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
  if (name.endsWith("_id") && type === "number") input.max = 2147483647;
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
function formModal(title, fields, onSubmit, success, refresh = render) {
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
    if (submit.disabled) return;
    submit.disabled = true;
    error.hidden = true;
    try {
      const result = await onSubmit(Object.fromEntries(new FormData(form)));
      $("modal").close();
      await refresh(result);
      showNotice(
        typeof success === "function"
          ? success(result)
          : success || "Операция выполнена",
      );
    } catch (err) {
      error.textContent = err.message;
      error.hidden = false;
    } finally {
      submit.disabled = false;
    }
  });
  openModal(title, form);
  return form;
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
  const accounts = [];
  let batch;
  do {
    batch = await api(
      `/accounts?client_id=${clientId}&limit=100&offset=${accounts.length}`,
    );
    accounts.push(...batch);
  } while (batch.length === 100);
  return accounts.filter((a) => a.account_type === "client");
}
function clientIdField(clientId) {
  return field("client_id", "ID клиента", "number", {
    value: clientId || user.client_id || "",
    min: 1,
    readonly: Boolean(clientId) || user.role === "client",
  });
}

function openAccount(clientId) {
  return api("/accounts", "POST", { client_id: clientId });
}

async function accountOwner(id) {
  try {
    const owner = await api(`/clients/${id}`);
    return owner.full_name;
  } catch (err) {
    if (err.status === 404)
      throw new Error(`Клиент № ${id} не найден. Проверьте ID в разделе «Клиенты».`);
    throw err;
  }
}

function accountCreate(source) {
  const clientId = source?.client_id || (user.role === "client" ? user.client_id : null);
  const client = clientIdField(clientId);
  const input = client.querySelector("input");
  if (!clientId) input.value = filters.client_id || "";
  const hint = element("p", "", "hint");
  hint.setAttribute("aria-live", "polite");
  const form = formModal(
    clientId ? `Открыть счёт клиенту № ${clientId}` : "Открыть счёт",
    [client, hint],
    () => {
      input.readOnly = true;
      return openAccount(input.valueAsNumber).finally(() => {
        input.readOnly = Boolean(clientId);
      });
    },
    (r) => `Открыт счёт ${r.account_number} (ID ${r.account_id})`,
    () => navigate("accounts", "Счета", { client_id: input.value, direction: "desc" }),
  );
  const submit = form.querySelector('[type="submit"]');
  submit.textContent = "Открыть счёт";
  let timer;
  let revision = 0;
  const checkOwner = async () => {
    const id = input.valueAsNumber;
    const current = ++revision;
    clearTimeout(timer);
    submit.disabled = true;
    if (!input.validity.valid || !Number.isInteger(id)) {
      hint.textContent = "Введите ID из раздела «Клиенты». У одного клиента может быть несколько счетов.";
      return;
    }
    hint.textContent = "Проверяем владельца счёта…";
    try {
      const name = await accountOwner(id);
      if (current !== revision) return;
      hint.textContent = `Владелец нового счёта — ${name} (ID ${id}).`;
      submit.disabled = false;
    } catch (err) {
      if (current === revision) hint.textContent = err.message;
    }
  };
  input.addEventListener("input", () => {
    ++revision;
    submit.disabled = true;
    form.querySelector(".error").hidden = true;
    hint.textContent = "Проверяем владельца счёта…";
    clearTimeout(timer);
    timer = setTimeout(checkOwner, 200);
  });
  $("modal").addEventListener("close", () => {
    clearTimeout(timer);
    ++revision;
  }, { once: true });
  checkOwner();
}

function openForClient(row) {
  return button("Открыть счёт", () => accountCreate(row));
}
function deposit(row) {
  formModal(
    "Пополнение счёта",
    [field("amount", "Сумма, ₽", "number", { min: 0.01, step: 0.01 })],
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
    a.append(button("+ Открыть счёт", () => accountCreate(), "primary"));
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
            button("Заявка", () => safe(() => applicationCreate(row))),
            button("Пополнить", () => deposit(row)),
            button("Перевести", () => transfer(row)),
          );
        if (employee() && row.account_type === "client")
          a.push(
            button("Открыть ещё один счёт", () => accountCreate(row)),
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
function accountTitle(row) {
  return `${row.account_number} · ID ${row.account_id} · ${currency(row.balance)}`;
}

async function applicationCreate(source) {
  const ps = await products();
  const client = clientIdField();
  const clientInput = client.querySelector("input");
  const account = field("account_id", "Счёт зачисления", "select");
  const accounts = account.querySelector("select");
  const addAccount = button("Открыть новый счёт", async () => {
    if (!clientInput.reportValidity() || addAccount.disabled) return;
    const clientId = clientInput.valueAsNumber;
    addAccount.disabled = submit.disabled = true;
    clientInput.readOnly = true;
    hint.textContent = "Открываем счёт…";
    try {
      const created = await openAccount(clientId);
      if (!form.isConnected || !$("modal").open) return;
      const title = accountTitle({ ...created, balance: 0 });
      accounts.add(new Option(title, created.account_id));
      accounts.value = created.account_id;
      accounts.disabled = false;
      hint.textContent = `Открыт и выбран счёт ${created.account_number} клиента № ${clientId}.`;
    } catch (err) {
      hint.textContent = err.message;
    } finally {
      clientInput.readOnly = user.role === "client";
      addAccount.disabled = false;
      submit.disabled = accounts.disabled;
    }
  }, "link-button");
  const hint = element("p", "", "hint");
  hint.setAttribute("aria-live", "polite");
  const product = field("product_id", "Тип кредита", "select", {
    choices: ps.map((p) => [p.product_id, p.title]),
  });
  const amount = field("amount", "Сумма, ₽", "number", {
    min: 0.01,
    step: 0.01,
  });
  const term = field("term_months", "Срок, месяцев", "number");
  const conditions = element("p", "", "hint");
  const form = formModal(
    "Новая кредитная заявка",
    [client, account, hint, addAccount, product, amount, term, conditions],
    (d) => {
      if (!d.account_id || accounts.disabled || addAccount.disabled)
        throw new Error("Выберите счёт клиента");
      return api("/applications", "POST", d);
    },
    (r) => `Заявка № ${r.application_id} создана`,
  );
  const submit = form.querySelector('[type="submit"]');
  const productInput = product.querySelector("select");
  const amountInput = amount.querySelector("input");
  const months = term.querySelector("input");
  const updateTerms = () => {
    const item = ps.find((p) => String(p.product_id) === productInput.value);
    months.min = item.min_term_months;
    months.max = item.max_term_months;
    months.value = Math.min(
      Number(months.max),
      Math.max(Number(months.min), Number(months.value || 12)),
    );
    months.readOnly = months.min === months.max;
    const installment = item.product_type === "installment";
    amountInput.max = installment ? 300000 : 999999999999.99;
    const terms = months.readOnly ? months.min : `${months.min}–${months.max}`;
    const detail = installment
      ? "До 300 000 ₽ под 0 %."
      : item.product_type === "mortgage"
        ? "Возраст на дату заявки — от 21 до 55 лет."
        : "Возраст от 18 лет.";
    conditions.textContent = `Срок: ${terms} мес. ${detail}`;
  };
  productInput.addEventListener("change", updateTerms);
  updateTerms();
  clientInput.value =
    source?.client_id || user.client_id || filters.client_id || "";
  let requestId = 0;
  let timer;
  const updateAccounts = async () => {
    const clientId = clientInput.valueAsNumber;
    const current = ++requestId;
    clearTimeout(timer);
    accounts.replaceChildren();
    addAccount.disabled = accounts.disabled = submit.disabled = true;
    if (!clientInput.validity.valid || !Number.isInteger(clientId)) {
      hint.textContent = "Укажите ID клиента, чтобы выбрать его счёт.";
      return;
    }
    hint.textContent = "Загружаем счета клиента…";
    try {
      const name = await accountOwner(clientId);
      if (current !== requestId) return;
      const rows = await ownAccounts(clientId);
      if (current !== requestId) return;
      addAccount.disabled = false;
      if (!rows.length) {
        hint.textContent =
          `${name}. У клиента пока нет счетов. Откройте первый счёт ниже.`;
        return;
      }
      if (rows.length > 1) accounts.add(new Option("Выберите счёт", ""));
      for (const row of rows)
        accounts.add(new Option(accountTitle(row), row.account_id));
      if (source?.account_id && clientId === source.client_id)
        accounts.value = source.account_id;
      accounts.disabled = submit.disabled = false;
      hint.textContent = name + ". " + (
        rows.length === 1
          ? "Выбран единственный счёт клиента."
          : "Сверьте номер счёта перед выдачей.");
    } catch (err) {
      if (current === requestId) hint.textContent = err.message;
    }
  };
  clientInput.addEventListener("input", () => {
    ++requestId;
    accounts.replaceChildren();
    addAccount.disabled = accounts.disabled = submit.disabled = true;
    hint.textContent = "Выбираем счета для нового клиента…";
    clearTimeout(timer);
    timer = setTimeout(updateAccounts, 200);
  });
  form.addEventListener("submit", () => clearTimeout(timer));
  $("modal").addEventListener(
    "close",
    () => {
      ++requestId;
      clearTimeout(timer);
    },
    { once: true },
  );
  await updateAccounts();
}
function applicationArrears(row) {
  return api(`/applications/${row.application_id}/arrears`);
}

function arrearsText(contract) {
  return `Договор № ${contract.loan_id} просрочен. ${contract.title}, сумма кредита ${currency(contract.amount)}, просрочено ${currency(contract.past_due)}.`;
}

async function showRejection(row) {
  const content = element("div");
  const title = `Причина отказа по заявке № ${row.application_id}`;
  if (row.rejection_reason) {
    content.append(element("strong", "Причина при отказе"), element("p", row.rejection_reason));
  }
  const details = element("section");
  details.setAttribute("aria-live", "polite");
  details.textContent = "Проверяем просрочку клиента…";
  content.append(details);
  openModal(title, content, true);
  try {
    const { on, contracts } = await applicationArrears(row);
    const date = new Date(on + "T00:00:00").toLocaleDateString("ru-RU");
    details.replaceChildren(element("h3", `Просрочка клиента № ${row.client_id} на ${date}`));
    if (!contracts.length) {
      if (!row.rejection_reason) content.prepend(element("p", "Причина при отказе не записана."));
      details.append(element("p", "Просроченных платежей на сегодня нет."));
      return;
    }
    details.append(
      table(contracts, ["loan_id", "status", "title", "amount", "past_due"]),
      element("p", "Сумма — сколько выдали по договору. Просрочено — невнесённая часть платежей, срок которых уже прошёл.", "hint"),
    );
  } catch (err) {
    details.textContent = `Не удалось получить задолженность: ${err.message}`;
  }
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
  const { contracts } = await applicationArrears(row);
  const reasons = contracts.map(arrearsText).join(" ");
  const suggestion =
    reasons.length <= 500
      ? reasons
      : `Просрочены платежи по ${contracts.length} договорам. ${arrearsText(contracts[0])}`;
  const form = formModal(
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
      field(
        "rate",
        `Годовая ставка, % (не больше ${Number(prod?.max_rate ?? 40)})`,
        "number",
        {
          min: 0,
          max: prod?.max_rate ?? 40,
          step: 0.01,
          value: proposed,
        },
      ),
      field("reason", "Причина отказа для клиента", "text", {
        value: suggestion,
        required: false,
      }),
    ],
    (d) => {
      const approve = d.approve === "true";
      if (!approve && !d.reason?.trim())
        throw new Error("Укажите причину отказа");
      return api(`/applications/${row.application_id}/decision`, "POST", {
        ...d,
        approve,
      });
    },
    (r) =>
      r.loan_id
        ? `Договор № ${r.loan_id} оформлен, график и проводки созданы`
        : "Заявка отклонена",
  );
  const { approve, reason, rate } = form.elements;
  if (prod?.product_type === "installment") rate.readOnly = true;
  reason.maxLength = 500;
  const toggle = () => {
    const accepted = approve.value === "true";
    reason.disabled = reason.closest("label").hidden = accepted;
    reason.required = !accepted;
    rate.disabled = rate.closest("label").hidden = !accepted;
    rate.required = accepted;
  };
  approve.addEventListener("change", toggle);
  toggle();
}
async function renderApplications() {
  const ps = await products();
  const rows = await api(queryPath("/applications")),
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
      [
        "product_id",
        "Тип кредита",
        [["", "Все"], ...ps.map((p) => [p.product_id, p.title])],
      ],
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
        "account_number",
        "amount",
        "term_months",
        "status",
        "created_at",
      ],
      (row) => {
        const accountActions = employee() ? [openForClient(row)] : [];
        if (row.status === "rejected")
          accountActions.unshift(button("Причина", () => showRejection(row)));
        if (row.status !== "new" || !canWrite()) return accountActions;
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
        return a.concat(accountActions);
      },
    ),
    paging(rows),
  );
  return p;
}
function pay(row, advance = false) {
  formModal(
    advance ? "Авансовое погашение" : "Очередной платёж",
    [field("amount", "Сумма, ₽", "number", { min: 0.01, step: 0.01 })],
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
      "payment_no",
      "paid_at",
      "amount",
      "operation_id",
    ]),
  );
  openModal(`Договор № ${row.loan_id}`, p, true);
}
async function renderLoans() {
  const ps = await products();
  const rows = await api(queryPath("/loans")),
    p = panel("Кредитные договоры");
  p.append(
    filterForm([
      ["status", "Статус", statusLoans],
      [
        "product_id",
        "Тип кредита",
        [["", "Все"], ...ps.map((p) => [p.product_id, p.title])],
      ],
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
        "product_title",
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
        `Срок ${r.min_term_months === r.max_term_months ? r.min_term_months : r.min_term_months + "–" + r.max_term_months} мес. · Возраст ${r.product_type === "mortgage" ? "21–55" : "от " + r.min_age} лет${r.product_type === "installment" ? " · До 300 000 ₽" : ""}`,
      ),
    );
    grid.append(c);
  }
  p.append(grid);
  return p;
}
function nameFields(row = {}) {
  return [
    field("last_name", "Фамилия", "text", { value: row.last_name, maxLength: 150 }),
    field("first_name", "Имя", "text", { value: row.first_name, maxLength: 150 }),
    field("middle_name", "Отчество (при наличии)", "text", {
      value: row.middle_name || "", maxLength: 150, required: false,
    }),
  ];
}
function createClient() {
  formModal(
    "Новый клиент",
    [
      ...nameFields(),
      field("passport", "Паспорт (серия и номер)", "text", {
        minLength: 3,
        maxLength: 20,
      }),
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
            openForClient(r),
            button("Заявка", () => safe(() => applicationCreate(r))),
            button("Править", () =>
              formModal(
                "Данные клиента",
                [
                  ...nameFields(r),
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
  const updateReportDate = () => {
    dateInput.disabled = sel.value === "contracts";
    dateInput.value = dateInput.disabled ? today() : dateValue;
  };
  sel.addEventListener("change", updateReportDate);
  updateReportDate();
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
        : selected === "contracts"
          ? "Просрочка на сегодня. Сумма — сколько выдано, просрочено — сколько уже нужно было внести."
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
