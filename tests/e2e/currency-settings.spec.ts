import { expect, test, type Page } from "@playwright/test";

const credentials = { password: "Currency-E2E-Only!" };

async function login(page: Page, email: string) {
  await page.goto("/login");
  await page.getByPlaceholder("admin@company.com").fill(email);
  await page.getByPlaceholder("••••••••").fill(credentials.password);
  await page.getByRole("button", { name: /ဝင်မည်/ }).click();
  await expect(page).toHaveURL(/\/dashboard$/);
  await page
    .locator('[data-stailla-transition="true"]')
    .waitFor({ state: "detached", timeout: 20000 });
  await page.goto("/settings");
}

async function openCurrency(page: Page) {
  await page.getByRole("button", { name: "Currency & Exchange Rates" }).click();
  await expect(
    page.getByRole("heading", {
      name: "ကုမ္ပဏီ၏ အခြေခံငွေကြေး (Functional Currency)",
    }),
  ).toBeVisible();
}

test.beforeEach(async ({ request }) => {
  await request.post("http://127.0.0.1:54321/__test/reset");
});

test("Owner sets functional currency once; UI reflects immutable configured state", async ({
  page,
}) => {
  await login(page, "owner@currency.test");
  await openCurrency(page);
  await expect(
    page.getByRole("button", { name: "Functional Currency သတ်မှတ်မည်" }),
  ).toBeVisible();
  await page.locator("select").first().selectOption("MMK");
  await page
    .getByRole("button", { name: "Functional Currency သတ်မှတ်မည်" })
    .click();
  await expect(page.getByText(/Functional Currency သတ်မှတ်ပြီးပါပြီ/)).toBeVisible();
  await expect(page.getByText("MMK — Myanmar Kyat")).toBeVisible();
  await expect(
    page.getByRole("button", { name: "Functional Currency သတ်မှတ်မည်" }),
  ).toHaveCount(0);
});

test("Finance submits a rate; submitter cannot review; a different Finance user can approve", async ({
  browser,
  page,
}) => {
  await login(page, "owner@currency.test");
  await openCurrency(page);
  await page.locator("select").first().selectOption("MMK");
  await page
    .getByRole("button", { name: "Functional Currency သတ်မှတ်မည်" })
    .click();
  await expect(page.getByText("MMK — Myanmar Kyat")).toBeVisible();

  const submitter = await browser.newPage();
  await login(submitter, "finance@currency.test");
  await expect(
    submitter.getByRole("button", { name: "Currency & Exchange Rates" }),
  ).toBeVisible();
  await expect(submitter.getByRole("button", { name: "ကုမ္ပဏီ" })).toHaveCount(0);
  await openCurrency(submitter);
  await expect(submitter.getByText("Exchange Rate အသစ်ထည့်ရန်")).toBeVisible();
  await submitter.locator('input[inputmode="decimal"]').fill("3500.125");
  await submitter.getByRole("button", { name: "Review အတွက် တင်သွင်းမည်" }).click();
  await expect(
    submitter.getByText("Rate ကို Review အတွက် တင်သွင်းပြီးပါပြီ။", { exact: false }),
  ).toBeVisible();
  await expect(
    submitter.getByText(
      "သင်တင်သွင်းထားသော Rate ဖြစ်သောကြောင့် အခြား Finance အသုံးပြုသူက စစ်ဆေးအတည်ပြုရပါမည်။",
    ),
  ).toBeVisible();
  await expect(submitter.getByRole("button", { name: "Approve" })).toHaveCount(
    0,
  );

  const reviewer = await browser.newPage();
  await login(reviewer, "reviewer@currency.test");
  await openCurrency(reviewer);
  await expect(reviewer.getByText("USD → MMK")).toBeVisible();
  await reviewer
    .getByPlaceholder("Review Reason မဖြစ်မနေထည့်ပါ")
    .fill("Independent review passed");
  await reviewer.getByRole("button", { name: "Approve" }).click();
  await expect(reviewer.getByText("Rate ကို Approve လုပ်ပြီးပါပြီ။")).toBeVisible();
  await expect(reviewer.getByText("အတည်ပြုပြီး")).toBeVisible();
  await submitter.close();
  await reviewer.close();
});

test("Admin without Finance permission cannot see the Currency tab", async ({
  page,
}) => {
  await login(page, "limited@currency.test");
  await expect(
    page.getByRole("button", { name: "Currency & Exchange Rates" }),
  ).toHaveCount(0);
});
