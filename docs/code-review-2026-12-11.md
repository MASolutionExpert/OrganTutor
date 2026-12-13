# Code Review — OrganTutor

تاریخ: ۱۱ دسامبر ۲۰۲۶
مخزن: `Selleo/mentingo`
نوع بررسی: استاتیک + ابزاری (بدون اجرای واقعی سرویس‌ها)

---

## ۱. چه چیزی واقعاً اجرا شد

| بررسی                               | نتیجه                              |
| ----------------------------------- | ---------------------------------- |
| `pnpm install --frozen-lockfile`    | ✅                                 |
| `pnpm packages:build`               | ✅ exit=0                          |
| typecheck وب (`tsc --noEmit`)       | ✅ exit=0                          |
| jest روی `outbox.publisher.spec.ts` | ✅ پاس                             |
| eslint روی ۳ فایل API + prettier    | ✅                                 |
| `pnpm audit --prod`                 | ⚠️ ۲۵ high / ۱۰۶ moderate / ۱۴ low |
| typecheck API                       | ❌ OOM (VM با ۴GB RAM)             |
| build وب                            | ❌ OOM                             |
| اجرای e2e / مایگریشن                | ❌ Docker و Postgres در دسترس نبود |

پس این سند تأیید رفتار در زمان اجرا نیست. هیچ فایلی جز این گزارش تغییر نکرده است.

---

## ۲. تصویر کلی

| مورد                        | مقدار                    |
| --------------------------- | ------------------------ |
| فایل TS/TSX                 | ۶٬۲۸۴ (~۷۹۷ هزار خط)     |
| جدول دیتابیس                | ۱۶۷ (۱۵۸ با `tenant_id`) |
| مایگریشن SQL                | ۲۸۳                      |
| کنترلر                      | ۱۰۱                      |
| `@RequirePermission`        | ۴۸۱                      |
| `@Public()`                 | ۹۱                       |
| فایل spec در API            | ۳۷۵ (۲۱۵ تای آن e2e)     |
| فایل تست وب                 | ۴۵۲                      |
| spec پلی‌رایت               | ۱۳۳                      |
| ورک‌فلوی GitHub Actions     | ۲۲                       |
| `ENABLE ROW LEVEL SECURITY` | ۷۵                       |
| `CREATE POLICY`             | ۷۵                       |
| `FORCE ROW LEVEL SECURITY`  | ۰                        |

پشته: NestJS 10 + Drizzle + Postgres/pgvector در `apps/api`؛ Remix + Vite + React Router 6 در `apps/web`؛ Redis + BullMQ + Socket.IO + MinIO/S3 + Stripe.

---

## ۳. نقاط قوت

- **چند‌مستأجری جدی گرفته شده.** RLS + اینتِرَسپتور + سشن Drizzle آگاه از tenant + `set_config('app.tenant_id', …, true)` داخل تراکنش (`apps/api/src/storage/db/tenant-db-runner.service.ts`). کوئری بدون context با `MissingTenantContextError` رد می‌شود (fail-closed، نه fail-open).
- **Outbox درست پیاده شده.** claim با `for update skipLocked`، شناسه claim، آزادسازی claim رهاشده، backoff، وضعیت `DEAD` (`apps/api/src/outbox/outbox.repository.ts:71,118`).
- **نشست و ابطال.** `sessionVersion` + `assertUserSessionVersion` + ابطال روی Redis؛ کوکی‌ها `httpOnly`، `secure` در prod، `sameSite:"strict"`، و refresh cookie محدود به `path:/api/auth/refresh` (`apps/api/src/auth/token.service.ts:27-38`).
- **Rate limit دقیق و مسیرمحور.** ورود/فراموشی/لینک جادویی ۵ در دقیقه، ثبت‌نام/ریست/MFA ۱۰ در دقیقه، کلید integration با هش (`apps/api/src/rate-limit/`).
- **آپلود امن.** تشخیص magic bytes، تبدیل SVG به WebP با rasterize، `limitInputPixels`، timeout (`apps/api/src/utils/normalizeUploadedFile.ts`).
- **HTML.** `escapeHtml` / `escapeCssUrl` در گواهی، allow-list در `sanitizeRichText` و `iframeUrls`.
- **انتظام کد.** `eslint-disable` در `apps/api/src` صفر؛ `as any` غیر‌تستی ۱۱؛ `@ts-ignore` یک.
- **تست.** هرم تست متعادل است: unit + e2e در API، Vitest و ۱۳۳ spec پلی‌رایت در وب.

---

## ۴. یافته‌های P0

### P0-1 — RLS در استقرار production عملاً خاموش است

زنجیره استدلال:

1. `apps/api/src/common/configuration/database.ts:18-19`: هر دو `urlApp` و `urlAdmin` به `DATABASE_URL` برمی‌گردند.
2. `.github/workflows/deploy-learn-production.yml:72` و `:136`: تنها `DATABASE_URL` از parameter store تزریق می‌شود. `LMS_DATABASE_URL` و `MIGRATOR_DATABASE_URL` در هیچ ورک‌فلوی استقرار نیستند و فقط در `e2e.yml` و `accessibility-audit.yml` تعریف شده‌اند.
3. پس همان نقشی که مایگریشن را اجرا می‌کند (مالک جداول) نقش runtime است. مالک جدول بدون `FORCE ROW LEVEL SECURITY` از RLS معاف است — و این دستور در کل مایگریشن‌ها صفر بار آمده.
4. `apps/api/src/seed/database-role.ts:16-22`: ساخت `lms_app_user` (با `NOBYPASSRLS`) بیرون از محیط محلی رد می‌شود.

نتیجه: در production تنها لایه محافظ، فیلتر دستی `tenant_id` در کد است. یک `where` جاافتاده یعنی نشت داده بین مستأجرها. این خلاف `docs/architecture.md:81`، `docs/configuration.md:10,125` و `SECURITY.md:54` است.

اصلاح:

- `LMS_DATABASE_URL` و `MIGRATOR_DATABASE_URL` را در parameter store و هر دو بلوک `envs:` اضافه کن.
- در bootstrap، اگر `urlApp === urlAdmin` بود و محیط production/staging بود، کرش کن.
- یا `FORCE ROW LEVEL SECURITY` را روی همه جداول tenant اعمال کن.
- یک تست ضدرگرسیون روی تنظیمات اضافه کن.

### P0-2 — آسیب‌پذیری‌های dependency در prod (۲۵ high)

| پکیج            | نصب‌شده | وصله                                            |
| --------------- | ------- | ----------------------------------------------- |
| drizzle-orm     | 0.31.2  | `>=0.45.2` (CVE-2026-39356، SQLi در escape نام) |
| nodemailer      | 6.9.14  | `>=9.1.0`                                       |
| sharp           | 0.34.5  | `>=0.35.5`                                      |
| multer          | 2.0.2   | `>=2.5.0` (DoS)                                 |
| unzipper        | 0.12.3  | `>=0.12.4` (Zip Slip)                           |
| zod             | 3.25.76 | `>=4.6.6` (مصرف حافظه)                          |
| engine.io       | 6.6.12  | `>=6.6.13`                                      |
| basic-ftp       | 5.3.1   | `>=6.2.1`                                       |
| vite            | 5.4.11  | `>=6.4.4`                                       |
| react-router    | 6.30.4  | `>=7.18.3`                                      |
| @faker-js/faker | 8.4.1   | `>=10.4.1` (و در `dependencies` است، نه dev)    |
| extract-zip     | 2.0.1   | بدون وصله                                       |

برای drizzle: مسیر exploit را بررسی کردم — ۷ استفاده از `sql.identifier` و ۲۱۳ `.as(`، همه با نام ثابت یا غیر‌کاربری. پس امروز قابل بهره‌برداری نیست. ولی ارتقا مسدود است، چون `apps/api/src/storage/db/tenant-aware-session.ts:82` کلاس `PgSession` را monkey-patch می‌کند. `drizzle-orm@0.45.2` همین حالا در store موجود است؛ کار اصلی بازنویسی همان patch است.

---

## ۵. یافته‌های P1

### P1-1 — هیچ هدر امنیتی وجود ندارد

`helmet` در پروژه نیست. `apps/web/nginx.conf` فقط `Cache-Control` می‌گذارد (خطوط ۲۵ و ۲۹). پس CSP، HSTS، `X-Frame-Options` و `Referrer-Policy` نیست.

اثر: ۱۰ مورد `dangerouslySetInnerHTML` در وب (گواهی، عنوان سؤال، اسکریپت pre-paint) و CSP تنها لایه‌ی دفاعی در برابر XSS را ندارند. دفاع فعلی فقط escape در React و sanitizer دستی است.

اصلاح: `helmet` با CSP گزارش‌محور (`report-only`) در API شروع کن؛ در nginx هم `Content-Security-Policy`، `Strict-Transport-Security`، `X-Content-Type-Options: nosniff` و `Referrer-Policy` اضافه کن. اسکریپت inline را با nonce یا hash مجاز کن.

### P1-2 — CORS در حالت پیکربندی ناقص باز می‌شود

`apps/api/src/utils/cors.ts:60`: اگر فهرست مجاز خالی باشد، همه originها پذیرفته می‌شوند (`callback(null, true)`). فهرست از env، دامنه‌ی tenant و originهای integration ساخته می‌شود. یک env جاافتاده یا غلط‌تایپی، CORS را با `credentials: true` کاملاً باز می‌کند.

اصلاح: در production، فهرست خالی باید خطا بدهد یا همه را رد کند. حالت باز فقط برای development.

### P1-3 — انتخاب tenant از روی کوئری‌استرینگ بدون allow-list

`apps/api/src/storage/db/tenant-resolver.service.ts:124`: مقدار `tenantOrigin` از query مقدم بر Referer/Origin/`x-forwarded-host` خوانده می‌شود و هیچ allow-list ندارد.

این دور زدن احراز هویت نیست (tenant کاربر نهایی برنده است)، ولی امکان شناسایی tenantها، هدف‌گیری صفحه ورود و سوء‌استفاده از rate-limit را می‌دهد.

اصلاح: برای `tenantOrigin` هم همان allow-list دامنه‌ها را اعمال کن؛ فقط مسیرهای callback را مجاز کن.

### P1-4 — خطای Stripe بلعیده می‌شود

`apps/api/src/stripe/stripe.controller.ts:132,139,141`:

- رویداد ناشناخته با `console.log` رد می‌شود.
- `catch` عمومی همیشه `200` و `{ clientSecret: 22 }` برمی‌گرداند — یک مقدار جعلیِ ۲۲ در قرارداد پاسخ.
- پس Stripe هرگز retry نمی‌کند و رخدادی مثل ثبت‌نام پس از پرداخت بی‌صدا از دست می‌رود.

`apps/api/src/stripe/stripeWebhook.handler.ts:41` هم خطا را log و `null` برمی‌گرداند.

اصلاح: در خطای پردازش، `400`/`5xx` برگردان تا Stripe retry کند؛ `console` را با `Logger` عوض کن؛ فیلد `clientSecret` جعلی را از schema حذف کن.

### P1-5 — تنها یک جدول tenant بدون RLS

بررسی خودکار روی هر ۱۵۸ جدول دارای `tenant_id`: تنها `hosted_videos` (ساخته‌شده در `apps/api/src/storage/migrations/0220_course_transfer_reliability.sql`) سیاست RLS ندارد. جدول‌های `course_transfer_*` هم `tenant_id` ندارند و از `DB_ADMIN` خوانده می‌شوند.

`apps/api/src/file/hosted-video.repository.ts` فقط از `DB_ADMIN` استفاده می‌کند و همه کوئری‌ها فیلتر صریح `tenantId` دارند. پس امروز نشت نیست، ولی تنها جایی است که جداسازی کاملاً به کد وابسته است.

اصلاح: سیاست RLS اضافه کن یا حداقل یک کامنت و تست محافظ بگذار.

---

## ۶. یافته‌های P2

### P2-1 — دفاع CSRF فقط با SameSite

هیچ CSRF token یا بررسی Origin در مسیرهای تغییر‌دهنده نیست. دفاع فعلی فقط `sameSite:"strict"` و `Content-Type: application/json` است. تا وقتی همین بماند کافی است، ولی اگر یک integration نیاز به `SameSite=lax` یا فرم cross-site پیدا کند، حفره باز می‌شود.

اصلاح: بررسی `Origin`/`Sec-Fetch-Site` روی متدهای غیر GET اضافه کن (سبک‌تر از token).

### P2-2 — مستندات integration برای هر کاربر لاگین‌شده باز است

`apps/api/src/common/utils/swagger-docs-access.ts:17-23`: مسیرهای `/api/integration` فقط با یک access token معتبر محافظت می‌شوند، نه با کلید integration یا نقش ادمین. هر دانشجو می‌تواند قرارداد کامل API را بخواند. مستندات اصلی در prod بسته است (خوب)، ولی این یکی باید نقش‌محور شود.

### P2-3 — کانتینرها با کاربر root اجرا می‌شوند

`api.Dockerfile` و `web.Dockerfile` هیچ دستور `USER` ندارند. تصویر API شامل LibreOffice، Chromium و ffmpeg است — سطح حمله بزرگ. اصلاح: `USER node` (یا کاربر اختصاصی) و `--cap-drop` در زمان اجرا.

### P2-4 — هیچ اسکن زنجیره تأمین در CI نیست

`.github/` فقط `workflows/`، `tasks/`، `ISSUE_TEMPLATE` و `pull_request_template.md` دارد. `dependabot.yml`، CodeQL یا secret scanning نیست — در حالی که ۲۵ high advisory باز است.

اصلاح: Dependabot برای npm+Docker+Actions، CodeQL برای JS/TS، و `pnpm audit --prod` به‌عنوان gate غیرمسدودکننده شروع.

### P2-5 — سه کنترلر بدون اعلان دسترسی

`live-creators`، `self-onboarding` و `ai-person-references` نه `@RequirePermission` دارند نه `@Public()`؛ بررسی در service انجام می‌شود. کار می‌کند، ولی از دید بازبینی امنیتی یک استثنای نامرئی است. اصلاح: `@Public()` یا `@RequirePermission` صریح اضافه کن تا در grep قابل حسابرسی باشد.

### P2-6 — لاگ‌های پراکنده و سطح دسترسی باز‌تر از انتظار

`console.log` غیر‌تستی در API دو مورد است (Stripe، بالا دیدی). این عدد خوب است؛ فقط آن دو مورد را به `Logger` منتقل کن.

---

## ۷. بدهی فنی

| فایل                                                         | خط     | مشکل                                                           |
| ------------------------------------------------------------ | ------ | -------------------------------------------------------------- |
| `apps/web/app/api/generated-api.ts`                          | ۵۴٬۵۹۴ | فایل تولیدی غول؛ هر تغییر قرارداد یک diff غیرقابل‌مرور می‌سازد |
| `apps/api/src/storage/schema/index.ts`                       | ۳٬۸۷۳  | همه جدول‌ها در یک فایل                                         |
| `apps/api/src/course/.../master-course.e2e-spec.ts`          | ۲٬۶۱۸  | تست غول                                                        |
| `apps/api/src/seed/nice-data-seeds.ts`                       | ۲٬۴۷۷  | داده seed درون کد                                              |
| `apps/web/app/modules/.../CourseGenerationSession.tsx`       | ۲٬۰۷۶  | کامپوننت غول                                                   |
| `apps/api/src/learning-path/.../learning-path.repository.ts` | ۱٬۷۷۷  | ریپازیتوری غول                                                 |
| `apps/web/.../AuthoringAssistantMessages.test.tsx`           | ۲٬۱۳۶  | تست غول                                                        |

موارد دیگر:

- **drizzle-orm 0.31 + monkey-patch `PgSession`** — بزرگ‌ترین قفل فنی پروژه. ارتقا به 0.45.x را عملاً متوقف کرده و همان CVE را باز نگه داشته.
- **مستندات متناقض.** `docs/architecture.md:81`، `docs/configuration.md:10,125` و `SECURITY.md:54` ادعای نقش با کمترین دسترسی می‌کنند؛ در production درست نیست (P0-1).
- **سازگاری نسخه Node.** `engines.node` در ریشه `>=24.22.3` است؛ VM با 24.22.1 فقط warning داد. تصاویر Docker از 24.22.3 استفاده می‌کنند — پس تفاوت محلی/CI وجود دارد.
- **فایل‌های تولیدی دست‌نخورده بمانند.** طبق `AGENTS.md` نباید دستی ویرایش شوند؛ پس اصلاح آن‌ها یعنی اصلاح مولد/شکستن ماژول، نه فایل.

---

## ۸. ریسک عملیاتی

- **بازگردانی پس از فاجعه وابسته به یک نقش است.** با یک `DATABASE_URL` مشترک، امکان جداسازی دسترسی در زمان حادثه هم نیست.
- **`entrypoint.sh` چهار حالت دارد** (`server|migrate|seed|seed-prod|truncate-tables`). اجرای اشتباه `truncate-tables` روی محیط اشتباه، کل داده را می‌برد؛ هیچ گارد محیطی در اسکریپت دیده نشد.
- **بدون Docker در این VM، e2e و مایگریشن تأیید نشد.** پس نمی‌توانم بگویم ۲۸۳ مایگریشن از صفر روی یک دیتابیس خالی بالا می‌آید.
- **typecheck API کامل اجرا نشد** (OOM). ممکن است خطاهای تایپ در مسیرهایی باشد که تایپ‌چک وب آن‌ها را نمی‌بیند.

---

## ۹. نقشه راه پیشنهادی

**هفته ۱ (P0)**

1. `LMS_DATABASE_URL`/`MIGRATOR_DATABASE_URL` را به parameter store و ورک‌فلو اضافه کن؛ گارد bootstrap برای برابری دو URL.
2. تصمیم بگیر: `FORCE ROW LEVEL SECURITY` یا نقش runtime جدا. یکی را کامل کن.
3. ارتقای `nodemailer`، `sharp`، `multer`، `unzipper`، `zod`، `engine.io` (بدون تغییر رفتار).

**هفته ۲–۳ (P1)** 4. هدرهای امنیتی: `helmet` + CSP در nginx (اول report-only). 5. CORS: فهرست خالی در prod = خطا. 6. Stripe: برگرداندن کد خطای درست، حذف `clientSecret` جعلی، `Logger`. 7. allow-list برای `tenantOrigin`.

**ماه ۱ (P2 + بدهی)** 8. Dependabot + CodeQL + `pnpm audit` در CI. 9. `USER` غیر‌root در هر دو Dockerfile. 10. آغاز کار جداسازی drizzle از patch (`tenant-aware-session.ts:82`) — این پیش‌نیاز هر ارتقای امنیتی آینده است. 11. تصحیح مستندات امنیتی که ادعای نادرست دارند.

---

## ۱۰. وضعیت GitHub

اپ GitHub از قبل وصل است: حساب `MASolutionExpert` (handle: `github_ewery-handy`)، با ۲FA روشن و ۱۰ ریپازیتوری. هیچ fork از `organ-tutor` روی این حساب نیست.

برای خواندن و بررسی، توکن اضافی لازم نیست. برای **push** یا **ساخت fork** باید یک Personal Access Token با scope `repo` در Freebuff در مسیر **Settings → Project settings → Secrets** با نام `GH_TOKEN` ذخیره شود. من آن را در هیچ فایل یا دستوری نمی‌نویسم.

همچنین: در این پوشه، `.git` به یک اشاره‌گر ساده تبدیل شده و فایل‌ها untracked هستند. هیچ commit یا push انجام نشده است.

---

## ۱۱. آنچه تأیید نشد

- اجرای e2e، مایگریشن، و رفتار runtime (بدون Docker/Postgres/Redis).
- typecheck کامل API و build وب (محدودیت RAM).
- رفتار واقعی RLS در دیتابیس production (فقط از روی کد و ورک‌فلو استنتاج شد؛ مقدار واقعی `DATABASE_URL` در parameter store را ندیدم).
