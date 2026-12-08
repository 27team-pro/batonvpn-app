#!/usr/bin/env python3
"""
Telegram-бот БатонVPN (batonbot).

Один файл, только стандартная библиотека Python 3.9+. Работает рядом с batond
на главном сервере: аккаунты, ключи и сроки хранит batond, бот ходит к нему
по http://127.0.0.1:8080/bot/* с секретом BATON_BOT_SECRET.

Что умеет:
  • приветствие с картинкой и кнопкой «Начать», главное меню;
  • «Моя подписка»: срок, ссылка подписки /sub для телефонов, ключи VLESS,
    одноразовый код для приложения на Mac/Windows;
  • покупка: тариф → срок → способ оплаты, оплата Telegram Stars (XTR);
  • реферальная программа (бонусные дни за первую оплату друга);
  • помощь (база знаний) и поддержка, о нас, наш канал;
  • языки: ru, en, uk, tr, fa.

Настройки — переменные окружения (на сервере /etc/batonvpn/bot.env, секреты
batond берутся из /etc/batonvpn/batond.env):
  BATON_TG_TOKEN       токен бота от @BotFather (обязательно)
  BATON_BOT_SECRET     общий секрет с batond (создаёт install.sh)
  BATON_API            адрес batond, по умолчанию http://127.0.0.1:8080
  BATON_TG_CHANNEL     ссылка на канал, например https://t.me/batonvpn
  BATON_TG_SUPPORT     ссылка на поддержку, например https://t.me/batonvpn_support
  BATON_ADMIN_TG_IDS   id админов через запятую: уведомления об оплатах, /stats, /code, /refund
  BATON_PRICES         JSON для смены цен: {"1": [150, 199], "12": [1100, 1490]} — месяцы: [звёзды, рубли]
"""
import html
import json
import os
import sys
import threading
import time
import traceback
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime

ENV = os.environ.get
TG_TOKEN = ENV("BATON_TG_TOKEN", "")
API = ENV("BATON_API", "http://127.0.0.1:8080").rstrip("/")
SECRET = ENV("BATON_BOT_SECRET", "")
ADMIN_TOKEN = ENV("BATON_ADMIN_TOKEN", "")
SITE = ENV("BATON_SITE", "https://batonvpn.com").rstrip("/")
IMG = ENV("BATON_BOT_IMG", SITE + "/img/bot/welcome.jpg")
ANIM = ENV("BATON_BOT_ANIM", SITE + "/img/bot/game.mp4")  # мини-игра: Батон перепрыгивает блокировки
MENU_IMG = ENV("BATON_BOT_MENU_IMG", SITE + "/img/bot/menu.jpg")  # пиксельный Батон над главным меню
CHANNEL = ENV("BATON_TG_CHANNEL", "")
SUPPORT = ENV("BATON_TG_SUPPORT", "")
PAY_URL = ENV("BATON_PAY_URL", "")  # оплата картой на сайте, {token} заменяется
ADMINS = {int(x) for x in ENV("BATON_ADMIN_TG_IDS", "").replace(",", " ").split() if x.isdigit()}
PENDING_PATH = ENV("BATON_BOT_PENDING", "/var/lib/batonvpn/bot-pending.json")

# Тариф один: «Батон», до 3 устройств. Срок в месяцах: (звёзды, рубли для справки).
# Курс: 1 ⭐ ≈ $0.02 для покупателя (≈ 1,65 ₽ при $1 ≈ 83 ₽).
PRICES = {1: (150, 199), 3: (400, 549), 6: (750, 990), 12: (1100, 1490)}
try:
    PRICES = {int(k): tuple(v) for k, v in json.loads(ENV("BATON_PRICES", "") or "{}").items()} or PRICES
except Exception:  # noqa
    pass
DAYS = {1: 30, 3: 90, 6: 180, 12: 365}
PLAN = "std"
LANGS = ["ru", "en", "uk", "tr", "fa"]
LANG_NAMES = {"ru": "🇷🇺 Русский", "en": "🇬🇧 English", "uk": "🇺🇦 Українська", "tr": "🇹🇷 Türkçe", "fa": "🇮🇷 فارسی"}


def log(*a):
    print(datetime.now().strftime("%H:%M:%S"), *a, flush=True)


# ---------------------------------------------------------------- тексты

T = {
    "ru": {
        "welcome": "<b>Батон VPN</b>\n\nVPN, который не видно. Для провайдера ваш трафик похож на заход на обычный сайт, поэтому Батон работает там, где другие VPN блокируют.\n\nВ приложении для Mac и Windows банки и Госуслуги открываются при включённом VPN. Регистрация не нужна, историю посещений не храним. Одна подписка на три устройства.\n\n90 дней бесплатно, потом 199 ₽ в месяц.",
        "btn_start": "🚀 Начать",
        "menu": "<b>Батон VPN</b>\n\nПодписка: {status}",
        "st_on": "до {date}",
        "st_trial": "пробная, до {date}",
        "st_off": "не активна",
        "btn_sub": "🔑 Моя подписка",
        "btn_buy": "💳 Купить подписку",
        "btn_ref": "🤝 Пригласить друга",
        "btn_login": "💻 Войти в приложение",
        "btn_channel": "📣 Наш канал",
        "btn_about": "🐰 О нас",
        "btn_help": "🛟 Помощь",
        "btn_lang": "🌐 Язык",
        "btn_back": "◀️ Назад",
        "btn_menu": "🏠 В меню",
        "sub": "<b>Моя подписка</b>\n\nСтатус: {status}\nОсталось: {left} дн.\nУстройств: {devices} из {max}\n\n<b>Телефон:</b> добавьте ссылку подписки в любой VLESS-клиент (v2RayTun, Hiddify, Happ, Streisand).\n<b>Mac и Windows:</b> скачайте Батон VPN и войдите по коду.",
        "btn_link": "🔗 Ссылка подписки",
        "btn_keys": "🗝 Ключи VLESS",
        "btn_code": "💻 Код для приложения",
        "btn_extend": "➕ Продлить",
        "btn_howto": "📖 Как подключить",
        "link": "<b>Ссылка подписки</b>\n\n<code>{url}</code>\n\nНажмите, чтобы скопировать, и вставьте в клиент: «+» → «Добавить из буфера». Новые серверы появятся в ней сами.\n\nСсылка личная, не пересылайте её.",
        "keys": "<b>Ключи VLESS</b>\n\n{keys}\n\nКаждый ключ ведёт на один сервер. Ссылка подписки удобнее: новые серверы появляются в ней сами.",
        "keys_none": "Подписка не активна, поэтому ключей нет. Продлить её можно в «Купить подписку».",
        "code": "<b>Код для приложения</b>\n\n<code>{code}</code>\n\nОткройте Батон VPN на Mac или Windows, нажмите «Активировать» и введите код.\n\nКод одноразовый и действует {min} мин. На одну подписку до {max} устройств.\n\nСкачать приложение: {site}",
        "tariff": "<b>Тариф</b>\n\n<b>Батон</b>\n• до {devices} устройств\n• все серверы, скорость и трафик без ограничений\n• провайдер видит обычный HTTPS, а не VPN (VLESS + Reality)",
        "btn_plan": "🥕 Батон · до {devices} устройств",
        "period": "<b>Срок подписки</b>\n\nЧем дольше срок, тем дешевле месяц. Дни добавятся к текущей подписке.",
        "m1": "1 месяц", "m3": "3 месяца", "m6": "6 месяцев", "m12": "12 месяцев",
        "method": "<b>Оплата</b>\n\nТариф: Батон, {period}\nК оплате: ⭐ {stars} (≈ {rub} ₽)\n\nВыберите способ оплаты:",
        "btn_stars": "⭐ Telegram Stars",
        "btn_card": "💳 Картой на сайте",
        "inv_title": "Батон VPN · {period}",
        "inv_desc": "Доступ к Батон VPN на {period}, до {devices} устройств. Срок добавится к текущей подписке.",
        "paid": "<b>Оплачено, спасибо!</b>\n\nПодписка до <b>{date}</b>.",
        "paid_later": "Оплата получена. Продлеваем подписку, через пару минут пришлём подтверждение.",
        "ref_bonus": "Друг оплатил подписку, вам <b>+{days} дн.</b> Подписка до <b>{date}</b>.",
        "ref": "<b>Пригласить друга</b>\n\nДруг получит 90 дней бесплатно. Когда он впервые оплатит подписку, вам добавим <b>{days} дн.</b>\n\nВаша ссылка:\n<code>{link}</code>\n\nПриглашено: {count}\nОплатили: {paid}",
        "btn_share": "📤 Отправить другу",
        "share": "Пользуюсь Батон VPN. Первые 90 дней бесплатно, регистрация не нужна",
        "about": "<b>О нас</b>\n\nБатон — наш кролик в оранжевом худи.\n\n• Протокол VLESS + Reality: провайдер видит обычный HTTPS\n• Серверы в Европе, скорость не режем\n• Историю посещений не храним\n• Приложения для Mac и Windows. На телефоне подойдёт любой VLESS-клиент, своё приложение скоро\n\nСайт: {site}",
        "help": "<b>Помощь</b>\n\nВыберите тему. Если ответа нет, напишите нам: отвечает человек, а не бот.",
        "kb_setup": "📲 Подключение и настройка",
        "kb_trouble": "🧩 Не подключается",
        "kb_app": "💻 Приложение Батон",
        "kb_ref": "🤝 Реферальная программа",
        "kb_pay": "💳 Оплата и возврат",
        "btn_support": "✉️ Написать в поддержку",
        "kb_setup_t": "<b>Подключение и настройка</b>\n\n<b>iPhone и iPad.</b> Скопируйте ссылку в «Моя подписка», установите v2RayTun или Streisand из App Store и нажмите «+» → «Добавить из буфера».\n\n<b>Android.</b> То же в v2RayTun или Hiddify из Google Play: «+» → «Импорт из буфера».\n\n<b>Mac и Windows.</b> Скачайте Батон VPN на {site}, нажмите «Активировать» и введите код из «Моя подписка» → «Код для приложения».\n\nПотом включите VPN.",
        "kb_trouble_t": "<b>Не подключается</b>\n\n1. Проверьте срок в «Моя подписка».\n2. Обновите подписку в клиенте (свайп вниз или кнопка обновления).\n3. Выберите другой сервер: у некоторых провайдеров один работает лучше другого.\n4. Отключите другие VPN и прокси.\n5. Смените сеть: Wi-Fi ↔ мобильный интернет.\n\nНе помогло? Напишите в поддержку и приложите скриншот ошибки.",
        "kb_app_t": "<b>Приложение Батон</b>\n\nДля Mac и Windows: {site}\nПри первом запуске включается пробный период. Чтобы перенести в приложение подписку из бота, возьмите код в «Моя подписка» → «Код для приложения».\n\nПриложение для телефона скоро. Пока подойдёт любой VLESS-клиент.",
        "kb_ref_t": "<b>Реферальная программа</b>\n\nВаша ссылка лежит в «Пригласить друга». Друг по ней получает 90 дней бесплатно, а вы {days} дн., когда он впервые оплатит подписку. Приглашать можно сколько угодно.",
        "kb_pay_t": "<b>Оплата и возврат</b>\n\nПлатите звёздами Telegram прямо в чате, купить их можно в настройках Telegram. Новый срок добавляется к текущему, ничего не сгорает.\n\nПроблема с платежом? Напишите /paysupport, разберёмся и, если нужно, вернём звёзды.",
        "lang": "Выберите язык:",
        "lang_set": "Готово",
        "paysupport": "Напишите в поддержку: {support}\nУкажите дату и сумму платежа. Разберёмся и, если нужно, вернём звёзды.",
        "terms": "Подписка даёт доступ к VPN на выбранный срок, до 3 устройств. Оплата звёздами Telegram. Если сервис не заработал, вернём звёзды по запросу в /paysupport. Использовать сервис для незаконных действий запрещено.",
        "error": "Что-то пошло не так. Попробуйте ещё раз через минуту.",
        "bad_price": "Цена изменилась, откройте покупку заново.",
        "btn_promo": "🎟 Промокод",
        "promo_ask": "Отправьте промокод одним сообщением:",
        "promo_ok": "Промокод принят: <b>+{days} дн.</b> Подписка до <b>{date}</b>.",
        "promo_bad": "Такого промокода нет или он уже использован.",
    },
    "en": {
        "welcome": "<b>Baton VPN</b>\n\nA VPN nobody can see. To your ISP your traffic looks like a visit to an ordinary website, so Baton keeps working where other VPNs get blocked.\n\nNo sign-up, and we don't keep your browsing history. One subscription covers three devices.\n\n90 days free, then 199 ₽ a month.",
        "btn_start": "🚀 Start",
        "menu": "<b>Baton VPN</b>\n\nSubscription: {status}",
        "st_on": "until {date}",
        "st_trial": "trial, until {date}",
        "st_off": "inactive",
        "btn_sub": "🔑 My subscription",
        "btn_buy": "💳 Buy subscription",
        "btn_ref": "🤝 Invite a friend",
        "btn_login": "💻 Log in to the app",
        "btn_channel": "📣 Our channel",
        "btn_about": "🐰 About us",
        "btn_help": "🛟 Help",
        "btn_lang": "🌐 Language",
        "btn_back": "◀️ Back",
        "btn_menu": "🏠 Menu",
        "sub": "<b>My subscription</b>\n\nStatus: {status}\nDays left: {left}\nDevices: {devices} of {max}\n\n<b>Phone:</b> add the subscription link to any VLESS client (v2RayTun, Hiddify, Happ, Streisand).\n<b>Mac and Windows:</b> download Baton VPN and log in with a code.",
        "btn_link": "🔗 Subscription link",
        "btn_keys": "🗝 VLESS keys",
        "btn_code": "💻 Code for the app",
        "btn_extend": "➕ Extend",
        "btn_howto": "📖 How to connect",
        "link": "<b>Subscription link</b>\n\n<code>{url}</code>\n\nTap to copy, then paste it into your client: “+” → “Import from clipboard”. New servers show up in it automatically.\n\nThe link is personal, don't share it.",
        "keys": "<b>VLESS keys</b>\n\n{keys}\n\nEach key points to one server. The subscription link is easier: new servers show up there automatically.",
        "keys_none": "Your subscription is inactive, so there are no keys yet. Extend it under “Buy subscription”.",
        "code": "<b>Code for the app</b>\n\n<code>{code}</code>\n\nOpen Baton VPN on Mac or Windows, tap “Activate” and enter the code.\n\nThe code works once and expires in {min} min. One subscription covers up to {max} devices.\n\nDownload the app: {site}",
        "tariff": "<b>Plan</b>\n\n<b>Baton</b>\n• up to {devices} devices\n• all servers, no speed or data limits\n• your ISP sees plain HTTPS, not a VPN (VLESS + Reality)",
        "btn_plan": "🥕 Baton · up to {devices} devices",
        "period": "<b>Subscription length</b>\n\nThe longer the term, the cheaper each month. Time is added to your current subscription.",
        "m1": "1 month", "m3": "3 months", "m6": "6 months", "m12": "12 months",
        "method": "<b>Payment</b>\n\nPlan: Baton, {period}\nTotal: ⭐ {stars}\n\nChoose a payment method:",
        "btn_stars": "⭐ Telegram Stars",
        "btn_card": "💳 Card on the website",
        "inv_title": "Baton VPN · {period}",
        "inv_desc": "Baton VPN access for {period}, up to {devices} devices. Time is added to your current subscription.",
        "paid": "<b>Paid, thank you!</b>\n\nYour subscription runs until <b>{date}</b>.",
        "paid_later": "Payment received. We're extending your subscription and will confirm in a couple of minutes.",
        "ref_bonus": "Your friend paid for a subscription, so you get <b>+{days} days</b>. Active until <b>{date}</b>.",
        "ref": "<b>Invite a friend</b>\n\nYour friend gets 90 days free, and you get <b>+{days} days</b> when they pay for the first time.\n\nYour link:\n<code>{link}</code>\n\nInvited: {count}\nPaid: {paid}",
        "btn_share": "📤 Send to a friend",
        "share": "I use Baton VPN. The first 90 days are free, no sign-up",
        "about": "<b>About us</b>\n\nBaton is our bunny in an orange hoodie.\n\n• VLESS + Reality: your ISP sees ordinary HTTPS\n• Servers in Europe, no speed caps\n• We don't keep browsing history\n• Apps for Mac and Windows. On phones any VLESS client works, our own app is coming\n\nWebsite: {site}",
        "help": "<b>Help</b>\n\nPick a topic. If it's not there, write to us: a person replies, not a bot.",
        "kb_setup": "📲 Setup",
        "kb_trouble": "🧩 Can't connect",
        "kb_app": "💻 Baton app",
        "kb_ref": "🤝 Referral program",
        "kb_pay": "💳 Payments and refunds",
        "btn_support": "✉️ Contact support",
        "kb_setup_t": "<b>Setup</b>\n\n<b>iPhone and iPad.</b> Copy the link in “My subscription”, install v2RayTun or Streisand from the App Store, then tap “+” → “Import from clipboard”.\n\n<b>Android.</b> Same in v2RayTun or Hiddify from Google Play: “+” → “Import from clipboard”.\n\n<b>Mac and Windows.</b> Download Baton VPN at {site}, tap “Activate” and enter the code from “My subscription” → “Code for the app”.\n\nThen turn the VPN on.",
        "kb_trouble_t": "<b>Can't connect</b>\n\n1. Check the end date in “My subscription”.\n2. Refresh the subscription in your client.\n3. Pick another server: with some ISPs one works better than another.\n4. Turn off other VPNs and proxies.\n5. Switch networks: Wi-Fi ↔ mobile data.\n\nStill stuck? Contact support and attach a screenshot of the error.",
        "kb_app_t": "<b>Baton app</b>\n\nFor Mac and Windows: {site}\nThe first launch starts a trial. To move your bot subscription to the app, get a code in “My subscription” → “Code for the app”.\n\nA phone app is coming. For now any VLESS client works.",
        "kb_ref_t": "<b>Referral program</b>\n\nYour link is in “Invite a friend”. A friend who joins through it gets 90 days free, and you get {days} days when they first pay. Invite as many friends as you like.",
        "kb_pay_t": "<b>Payments and refunds</b>\n\nPay with Telegram Stars right in the chat; you can buy Stars in Telegram settings. New time is added to your current term, nothing is lost.\n\nProblem with a payment? Send /paysupport and we'll sort it out and refund the Stars if needed.",
        "lang": "Choose a language:",
        "lang_set": "Done",
        "paysupport": "Contact support: {support}\nInclude the date and amount of the payment. We'll sort it out and refund the Stars if needed.",
        "terms": "A subscription gives VPN access for the chosen term on up to 3 devices. Payment is in Telegram Stars. Refunds on request via /paysupport if the service doesn't work for you. Using the service for illegal activity is prohibited.",
        "error": "Something went wrong. Please try again in a minute.",
        "bad_price": "The price has changed, please start the purchase again.",
        "btn_promo": "🎟 Promo code",
        "promo_ask": "Send your promo code in one message:",
        "promo_ok": "Promo code applied: <b>+{days} days</b>. Active until <b>{date}</b>.",
        "promo_bad": "This promo code doesn't exist or has already been used.",
    },
    "uk": {
        "welcome": "<b>Батон VPN</b>\n\nVPN, якого не видно. Для провайдера ваш трафік схожий на відвідування звичайного сайту, тому Батон працює там, де інші VPN блокують.\n\nРеєстрація не потрібна, історію відвідувань не зберігаємо. Одна підписка на три пристрої.\n\n90 днів безкоштовно, далі 199 ₽ на місяць.",
        "btn_start": "🚀 Почати",
        "menu": "<b>Батон VPN</b>\n\nПідписка: {status}",
        "st_on": "до {date}",
        "st_trial": "пробна, до {date}",
        "st_off": "неактивна",
        "btn_sub": "🔑 Моя підписка",
        "btn_buy": "💳 Купити підписку",
        "btn_ref": "🤝 Запросити друга",
        "btn_login": "💻 Увійти в застосунок",
        "btn_channel": "📣 Наш канал",
        "btn_about": "🐰 Про нас",
        "btn_help": "🛟 Допомога",
        "btn_lang": "🌐 Мова",
        "btn_back": "◀️ Назад",
        "btn_menu": "🏠 У меню",
        "sub": "<b>Моя підписка</b>\n\nСтатус: {status}\nЛишилося: {left} дн.\nПристроїв: {devices} з {max}\n\n<b>Телефон:</b> додайте посилання підписки в будь-який VLESS-клієнт (v2RayTun, Hiddify, Happ, Streisand).\n<b>Mac і Windows:</b> завантажте Батон VPN і увійдіть за кодом.",
        "btn_link": "🔗 Посилання підписки",
        "btn_keys": "🗝 Ключі VLESS",
        "btn_code": "💻 Код для застосунку",
        "btn_extend": "➕ Продовжити",
        "btn_howto": "📖 Як підключити",
        "link": "<b>Посилання підписки</b>\n\n<code>{url}</code>\n\nТоркніться, щоб скопіювати, і вставте в клієнт: «+» → «Додати з буфера». Нові сервери з'являться в ньому самі.\n\nПосилання особисте, не пересилайте його.",
        "keys": "<b>Ключі VLESS</b>\n\n{keys}\n\nКожен ключ веде на один сервер. Посилання підписки зручніше: нові сервери з'являються в ньому самі.",
        "keys_none": "Підписка неактивна, ключів поки немає. Продовжте її в розділі «Купити підписку».",
        "code": "<b>Код для застосунку</b>\n\n<code>{code}</code>\n\nВідкрийте Батон VPN на Mac або Windows, натисніть «Активувати» і введіть код.\n\nКод одноразовий і діє {min} хв. На одну підписку до {max} пристроїв.\n\nЗавантажити застосунок: {site}",
        "tariff": "<b>Тариф</b>\n\n<b>Батон</b>\n• до {devices} пристроїв\n• усі сервери, швидкість і трафік без обмежень\n• провайдер бачить звичайний HTTPS, а не VPN (VLESS + Reality)",
        "btn_plan": "🥕 Батон · до {devices} пристроїв",
        "period": "<b>Термін підписки</b>\n\nЩо довший термін, то дешевший місяць. Час додасться до поточної підписки.",
        "m1": "1 місяць", "m3": "3 місяці", "m6": "6 місяців", "m12": "12 місяців",
        "method": "<b>Оплата</b>\n\nТариф: Батон, {period}\nДо сплати: ⭐ {stars}\n\nОберіть спосіб оплати:",
        "btn_stars": "⭐ Telegram Stars",
        "btn_card": "💳 Карткою на сайті",
        "inv_title": "Батон VPN · {period}",
        "inv_desc": "Доступ до Батон VPN на {period}, до {devices} пристроїв. Термін додасться до поточної підписки.",
        "paid": "<b>Оплачено, дякуємо!</b>\n\nПідписка до <b>{date}</b>.",
        "paid_later": "Оплату отримано. Продовжуємо підписку, за кілька хвилин надішлемо підтвердження.",
        "ref_bonus": "Друг оплатив підписку, вам <b>+{days} дн.</b> Підписка до <b>{date}</b>.",
        "ref": "<b>Запросити друга</b>\n\nДруг отримає 90 днів безкоштовно. Коли він уперше оплатить підписку, вам додамо <b>{days} дн.</b>\n\nВаше посилання:\n<code>{link}</code>\n\nЗапрошено: {count}\nОплатили: {paid}",
        "btn_share": "📤 Надіслати другу",
        "share": "Користуюся Батон VPN. Перші 90 днів безкоштовно, реєстрація не потрібна",
        "about": "<b>Про нас</b>\n\nБатон — наш кролик у помаранчевому худі.\n\n• Протокол VLESS + Reality: провайдер бачить звичайний HTTPS\n• Сервери в Європі, швидкість не ріжемо\n• Історію відвідувань не зберігаємо\n• Застосунки для Mac і Windows. На телефоні підійде будь-який VLESS-клієнт, свій застосунок скоро\n\nСайт: {site}",
        "help": "<b>Допомога</b>\n\nОберіть тему. Якщо відповіді немає, напишіть нам: відповідає людина, а не бот.",
        "kb_setup": "📲 Підключення й налаштування",
        "kb_trouble": "🧩 Не підключається",
        "kb_app": "💻 Застосунок Батон",
        "kb_ref": "🤝 Реферальна програма",
        "kb_pay": "💳 Оплата й повернення",
        "btn_support": "✉️ Написати в підтримку",
        "kb_setup_t": "<b>Підключення й налаштування</b>\n\n<b>iPhone і iPad.</b> Скопіюйте посилання в «Моя підписка», встановіть v2RayTun або Streisand з App Store і натисніть «+» → «Додати з буфера».\n\n<b>Android.</b> Те саме у v2RayTun або Hiddify з Google Play: «+» → «Імпорт з буфера».\n\n<b>Mac і Windows.</b> Завантажте Батон VPN на {site}, натисніть «Активувати» і введіть код з «Моя підписка» → «Код для застосунку».\n\nПотім увімкніть VPN.",
        "kb_trouble_t": "<b>Не підключається</b>\n\n1. Перевірте термін у «Моя підписка».\n2. Оновіть підписку в клієнті.\n3. Виберіть інший сервер: у деяких провайдерів один працює краще за інший.\n4. Вимкніть інші VPN і проксі.\n5. Змініть мережу: Wi-Fi ↔ мобільний інтернет.\n\nНе допомогло? Напишіть у підтримку й додайте скриншот помилки.",
        "kb_app_t": "<b>Застосунок Батон</b>\n\nДля Mac і Windows: {site}\nПід час першого запуску вмикається пробний період. Щоб перенести в застосунок підписку з бота, візьміть код у «Моя підписка» → «Код для застосунку».\n\nЗастосунок для телефона скоро. Поки підійде будь-який VLESS-клієнт.",
        "kb_ref_t": "<b>Реферальна програма</b>\n\nВаше посилання є в «Запросити друга». Друг за ним отримує 90 днів безкоштовно, а ви {days} дн., коли він уперше оплатить підписку. Запрошувати можна скільки завгодно.",
        "kb_pay_t": "<b>Оплата й повернення</b>\n\nПлатіть зірками Telegram просто в чаті, купити їх можна в налаштуваннях Telegram. Новий термін додається до поточного, нічого не згорає.\n\nПроблема з платежем? Напишіть /paysupport, розберемося й за потреби повернемо зірки.",
        "lang": "Оберіть мову:",
        "lang_set": "Готово",
        "paysupport": "Напишіть у підтримку: {support}\nВкажіть дату й суму платежу. Розберемося й за потреби повернемо зірки.",
        "terms": "Підписка дає доступ до VPN на обраний термін, до 3 пристроїв. Оплата зірками Telegram. Якщо сервіс не запрацював, повернемо зірки на запит через /paysupport. Використовувати сервіс для незаконних дій заборонено.",
        "error": "Щось пішло не так. Спробуйте ще раз за хвилину.",
        "bad_price": "Ціна змінилася, почніть покупку заново.",
        "btn_promo": "🎟 Промокод",
        "promo_ask": "Надішліть промокод одним повідомленням:",
        "promo_ok": "Промокод прийнято: <b>+{days} дн.</b> Підписка до <b>{date}</b>.",
        "promo_bad": "Такого промокоду немає або його вже використано.",
    },
    "tr": {
        "welcome": "<b>Baton VPN</b>\n\nGörünmeyen VPN. İnternet sağlayıcınız için trafiğiniz sıradan bir site ziyareti gibi görünür, bu yüzden Baton diğer VPN'lerin engellendiği yerde çalışır.\n\nKayıt gerekmez, gezinme geçmişinizi tutmayız. Bir abonelik üç cihaza kadar geçerlidir.\n\nİlk 90 gün ücretsiz.",
        "btn_start": "🚀 Başla",
        "menu": "<b>Baton VPN</b>\n\nAbonelik: {status}",
        "st_on": "{date} tarihine kadar",
        "st_trial": "deneme, {date} tarihine kadar",
        "st_off": "aktif değil",
        "btn_sub": "🔑 Aboneliğim",
        "btn_buy": "💳 Abonelik satın al",
        "btn_ref": "🤝 Arkadaşını davet et",
        "btn_login": "💻 Uygulamaya giriş",
        "btn_channel": "📣 Kanalımız",
        "btn_about": "🐰 Hakkımızda",
        "btn_help": "🛟 Yardım",
        "btn_lang": "🌐 Dil",
        "btn_back": "◀️ Geri",
        "btn_menu": "🏠 Menü",
        "sub": "<b>Aboneliğim</b>\n\nDurum: {status}\nKalan gün: {left}\nBağlı uygulamalar: {devices}/{max}\n\n<b>Telefon</b>: abonelik bağlantısını herhangi bir VLESS istemcisine ekleyin (v2RayTun, Hiddify, Happ, Streisand).\n<b>Mac ve Windows</b>: Baton VPN uygulaması ve giriş kodu.",
        "btn_link": "🔗 Abonelik bağlantısı",
        "btn_keys": "🗝 VLESS anahtarları",
        "btn_code": "💻 Uygulama kodu",
        "btn_extend": "➕ Uzat",
        "btn_howto": "📖 Nasıl bağlanılır",
        "link": "<b>Abonelik bağlantısı</b>\n\n<code>{url}</code>\n\nKopyalamak için bağlantıya dokunun ve istemcinize ekleyin: “+” → “Panodan içe aktar”. Sunucular kendiliğinden güncellenir.\n\nBağlantı kişiseldir, kimseyle paylaşmayın.",
        "keys": "<b>VLESS anahtarları</b>\n\n{keys}\n\nBir anahtar bir sunucudur. Abonelik bağlantısı daha pratiktir: yeni sunucular kendiliğinden eklenir.",
        "keys_none": "Abonelik aktif değil, henüz anahtar yok. “Abonelik satın al” bölümünden uzatın.",
        "code": "<b>Uygulama kodu</b>\n\n<code>{code}</code>\n\nMac veya Windows'ta Baton VPN'i açın → “Etkinleştir” → kodu girin. Uygulama bu aboneliğe katılır.\n\nKod tek kullanımlıktır, {min} dk geçerlidir. Bir abonelik en fazla {max} cihaz içindir.\n\nUygulamayı indir: {site}",
        "tariff": "<b>Paket seçimi</b>\n\n<b>Baton</b>\n• {devices} cihaza kadar\n• tüm sunucular, hız ve trafik sınırı yok\n• VLESS + Reality: trafik sıradan HTTPS gibi görünür",
        "btn_plan": "🥕 Baton · {devices} cihaza kadar",
        "period": "<b>Abonelik süresi</b>\n\nSüre uzadıkça aylık fiyat düşer. Süre mevcut aboneliğinize eklenir.",
        "m1": "1 ay", "m3": "3 ay", "m6": "6 ay", "m12": "12 ay",
        "method": "<b>Ödeme</b>\n\nPaket: Baton, {period}\nTutar: ⭐ {stars}\n\nÖdeme yöntemini seçin:",
        "btn_stars": "⭐ Telegram Stars",
        "btn_card": "💳 Sitede kartla",
        "inv_title": "Baton VPN · {period}",
        "inv_desc": "{period} Baton VPN erişimi, {devices} cihaza kadar. Süre mevcut aboneliğinize eklenir.",
        "paid": "<b>Ödeme alındı, teşekkürler!</b>\n\nAboneliğiniz <b>{date}</b> tarihine kadar aktif.",
        "paid_later": "Ödeme alındı. Aboneliğinizi uzatıyoruz, birkaç dakika içinde onay göndereceğiz.",
        "ref_bonus": "Arkadaşınız abonelik satın aldı, size <b>+{days} gün</b>! <b>{date}</b> tarihine kadar aktif.",
        "ref": "<b>Arkadaşını davet et</b>\n\nArkadaşın 90 gün ücretsiz alır, o ilk kez ödeme yaptığında sen <b>+{days} gün</b> kazanırsın.\n\nBağlantın:\n<code>{link}</code>\n\nDavet edilen: {count}\nÖdeme yapan: {paid}",
        "btn_share": "📤 Arkadaşına gönder",
        "share": "Baton VPN kullanıyorum, ilk 90 gün ücretsiz",
        "about": "<b>Hakkımızda</b>\n\nBaton, trafiğinizi koruyan turuncu kapüşonlu bir tavşan.\n\n• VLESS + Reality: internet sağlayıcınız için sıradan HTTPS\n• Avrupa'da sunucular, hız sınırı yok\n• Gezinme geçmişi tutmuyoruz\n• Mac ve Windows uygulamaları; telefonda herhangi bir VLESS istemcisi çalışır (kendi uygulamamız yolda)\n\nSite: {site}",
        "help": "<b>Yardım</b>\n\nBir konu seçin. Cevap bulamazsanız bize yazın, gerçek insanlar yanıtlar.",
        "kb_setup": "📲 Kurulum",
        "kb_trouble": "🧩 Bağlanmıyor",
        "kb_app": "💻 Baton uygulaması",
        "kb_ref": "🤝 Davet programı",
        "kb_pay": "💳 Ödeme ve iade",
        "btn_support": "✉️ Desteğe yaz",
        "kb_setup_t": "<b>Kurulum</b>\n\n<b>iPhone / iPad</b>: App Store'dan v2RayTun veya Streisand yükleyin, “Aboneliğim”den bağlantıyı kopyalayın, ardından “+” → “Panodan içe aktar”.\n\n<b>Android</b>: Google Play'den v2RayTun veya Hiddify → “+” → “Panodan içe aktar”.\n\n<b>Mac ve Windows</b>: Baton VPN'i {site} adresinden indirin → “Etkinleştir” → “Aboneliğim” → “Uygulama kodu”.\n\nVPN'i açın, hazırsınız",
        "kb_trouble_t": "<b>Bağlanmıyor</b>\n\n1. “Aboneliğim”de bitiş tarihini kontrol edin.\n2. İstemcide aboneliği yenileyin.\n3. Listeden başka bir sunucu deneyin.\n4. Diğer VPN ve proxy'leri kapatın.\n5. Ağı değiştirin: Wi-Fi ↔ mobil veri.\n\nOlmadı mı? Hatanın ekran görüntüsüyle desteğe yazın.",
        "kb_app_t": "<b>Baton uygulaması</b>\n\nMac ve Windows için: {site}\nİlk açılışta deneme süresi verilir. Bottaki aboneliği uygulamada kullanmak için “Aboneliğim” → “Uygulama kodu”ndan kodu alın ve uygulamaya girin.\n\nTelefon uygulaması yolda; şimdilik herhangi bir VLESS istemcisi çalışır.",
        "kb_ref_t": "<b>Davet programı</b>\n\n“Arkadaşını davet et” bölümünde kişisel bağlantın var. Bu bağlantıyla gelen arkadaş 90 gün ücretsiz alır. İlk ödemesini yaptığında aboneliğine {days} gün ekleriz. Arkadaş sayısı sınırsız.",
        "kb_pay_t": "<b>Ödeme ve iade</b>\n\nÖdeme sohbet içinde Telegram Stars ile yapılır. Yıldızları Telegram ayarlarından alabilirsiniz. Süre mevcut sürenize eklenir.\n\nÖdemeyle ilgili sorun mu var? /paysupport yazın, çözer ve gerekirse yıldızları iade ederiz.",
        "lang": "Dil seçin:",
        "lang_set": "Tamam",
        "paysupport": "Ödeme soruları için desteğe yazın: {support}\nÖdemenin tarihini ve tutarını belirtin; çözer ve gerekirse yıldızları iade ederiz.",
        "terms": "Abonelik, seçilen süre boyunca 3 cihaza kadar VPN erişimi sağlar. Ödeme Telegram Stars ile yapılır. Hizmet çalışmazsa /paysupport üzerinden iade talep edilebilir. Hizmetin yasa dışı amaçlarla kullanılması yasaktır.",
        "error": "Bir şeyler ters gitti. Bir dakika sonra tekrar deneyin.",
        "bad_price": "Fiyat değişti, lütfen satın almaya yeniden başlayın.",
        "btn_promo": "🎟 Promosyon kodu",
        "promo_ask": "Promosyon kodunu tek mesajla gönderin:",
        "promo_ok": "Kod uygulandı: <b>+{days} gün</b>. <b>{date}</b> tarihine kadar aktif.",
        "promo_bad": "Bu kod yok veya zaten kullanılmış.",
    },
    "fa": {
        "welcome": "<b>Baton VPN</b>\n\nVPNی که دیده نمی‌شود. برای اینترنت‌دهنده، ترافیک شما مثل بازدید از یک سایت معمولی است؛ برای همین باتون جایی کار می‌کند که VPNهای دیگر مسدود می‌شوند.\n\nثبت‌نام لازم نیست و تاریخچه مرور شما را نگه نمی‌داریم. هر اشتراک تا سه دستگاه.\n\n۹۰ روز اول رایگان است.",
        "btn_start": "🚀 شروع",
        "menu": "<b>Baton VPN</b>\n\nاشتراک: {status}",
        "st_on": "تا {date}",
        "st_trial": "آزمایشی، تا {date}",
        "st_off": "غیرفعال",
        "btn_sub": "🔑 اشتراک من",
        "btn_buy": "💳 خرید اشتراک",
        "btn_ref": "🤝 دعوت از دوستان",
        "btn_login": "💻 ورود به برنامه",
        "btn_channel": "📣 کانال ما",
        "btn_about": "🐰 درباره ما",
        "btn_help": "🛟 راهنما",
        "btn_lang": "🌐 زبان",
        "btn_back": "◀️ بازگشت",
        "btn_menu": "🏠 منو",
        "sub": "<b>اشتراک من</b>\n\nوضعیت: {status}\nروزهای باقی‌مانده: {left}\nبرنامه‌های متصل: {devices} از {max}\n\n<b>گوشی</b>: لینک اشتراک را در هر کلاینت VLESS اضافه کنید (v2RayTun، Hiddify، Happ، Streisand).\n<b>مک و ویندوز</b>: برنامه Baton VPN و کد ورود.",
        "btn_link": "🔗 لینک اشتراک",
        "btn_keys": "🗝 کلیدهای VLESS",
        "btn_code": "💻 کد برنامه",
        "btn_extend": "➕ تمدید",
        "btn_howto": "📖 روش اتصال",
        "link": "<b>لینک اشتراک</b>\n\n<code>{url}</code>\n\nبرای کپی روی لینک بزنید و آن را در کلاینت اضافه کنید: «+» ← «وارد کردن از کلیپ‌بورد». سرورها خودکار به‌روز می‌شوند.\n\nاین لینک شخصی است، آن را با کسی به اشتراک نگذارید.",
        "keys": "<b>کلیدهای VLESS</b>\n\n{keys}\n\nهر کلید یک سرور است. لینک اشتراک راحت‌تر است: سرورهای جدید خودکار اضافه می‌شوند.",
        "keys_none": "اشتراک فعال نیست و هنوز کلیدی وجود ندارد. از بخش «خرید اشتراک» تمدید کنید.",
        "code": "<b>کد برنامه</b>\n\n<code>{code}</code>\n\nBaton VPN را در مک یا ویندوز باز کنید ← «فعال‌سازی» ← کد را وارد کنید. برنامه به همین اشتراک وصل می‌شود.\n\nکد یک‌بارمصرف است و {min} دقیقه اعتبار دارد. هر اشتراک تا {max} دستگاه.\n\nدانلود برنامه: {site}",
        "tariff": "<b>انتخاب طرح</b>\n\n<b>باتون</b>\n• تا {devices} دستگاه\n• همه سرورها، بدون محدودیت سرعت و حجم\n• VLESS + Reality: ترافیک شبیه HTTPS معمولی است",
        "btn_plan": "🥕 باتون · تا {devices} دستگاه",
        "period": "<b>مدت اشتراک</b>\n\nهرچه مدت طولانی‌تر، هر ماه ارزان‌تر. زمان به اشتراک فعلی اضافه می‌شود.",
        "m1": "۱ ماه", "m3": "۳ ماه", "m6": "۶ ماه", "m12": "۱۲ ماه",
        "method": "<b>پرداخت</b>\n\nطرح: باتون، {period}\nمبلغ: ⭐ {stars}\n\nروش پرداخت را انتخاب کنید:",
        "btn_stars": "⭐ Telegram Stars",
        "btn_card": "💳 کارت در سایت",
        "inv_title": "Baton VPN · {period}",
        "inv_desc": "دسترسی به Baton VPN برای {period}، تا {devices} دستگاه. زمان به اشتراک فعلی اضافه می‌شود.",
        "paid": "<b>پرداخت انجام شد، ممنونیم!</b>\n\nاشتراک شما تا <b>{date}</b> فعال است.",
        "paid_later": "پرداخت دریافت شد. در حال تمدید اشتراک هستیم و تا چند دقیقه دیگر تأیید می‌فرستیم.",
        "ref_bonus": "دوست شما اشتراک خرید؛ <b>+{days} روز</b> هدیه گرفتید! فعال تا <b>{date}</b>.",
        "ref": "<b>دعوت از دوستان</b>\n\nدوست شما ۹۰ روز رایگان می‌گیرد و وقتی اولین بار پرداخت کند، شما <b>+{days} روز</b> می‌گیرید.\n\nلینک شما:\n<code>{link}</code>\n\nدعوت‌شده: {count}\nپرداخت‌کرده: {paid}",
        "btn_share": "📤 ارسال برای دوست",
        "share": "از Baton VPN استفاده می‌کنم، ۹۰ روز اول رایگان است",
        "about": "<b>درباره ما</b>\n\nباتون خرگوشی با هودی نارنجی است که از ترافیک شما محافظت می‌کند.\n\n• VLESS + Reality: برای اینترنت‌دهنده مثل HTTPS معمولی است\n• سرورها در اروپا، بدون محدودیت سرعت\n• تاریخچه مرور را نگه نمی‌داریم\n• برنامه برای مک و ویندوز؛ در گوشی هر کلاینت VLESS کار می‌کند (برنامه خودمان به‌زودی)\n\nسایت: {site}",
        "help": "<b>راهنما</b>\n\nیک موضوع انتخاب کنید. جوابی پیدا نکردید؟ به ما پیام دهید، آدم‌های واقعی جواب می‌دهند.",
        "kb_setup": "📲 اتصال و تنظیمات",
        "kb_trouble": "🧩 وصل نمی‌شود",
        "kb_app": "💻 برنامه باتون",
        "kb_ref": "🤝 برنامه دعوت",
        "kb_pay": "💳 پرداخت و بازگشت وجه",
        "btn_support": "✉️ پیام به پشتیبانی",
        "kb_setup_t": "<b>اتصال و تنظیمات</b>\n\n<b>آیفون / آیپد</b>: v2RayTun یا Streisand را از App Store نصب کنید، لینک را از «اشتراک من» کپی کنید، سپس «+» ← «وارد کردن از کلیپ‌بورد».\n\n<b>اندروید</b>: v2RayTun یا Hiddify از Google Play ← «+» ← «وارد کردن از کلیپ‌بورد».\n\n<b>مک و ویندوز</b>: Baton VPN را از {site} دانلود کنید ← «فعال‌سازی» ← کد از «اشتراک من» ← «کد برنامه».\n\nVPN را روشن کنید، تمام",
        "kb_trouble_t": "<b>وصل نمی‌شود</b>\n\n۱. تاریخ پایان را در «اشتراک من» بررسی کنید.\n۲. اشتراک را در کلاینت به‌روز کنید.\n۳. سرور دیگری از فهرست را امتحان کنید.\n۴. VPN و پراکسی‌های دیگر را خاموش کنید.\n۵. شبکه را عوض کنید: وای‌فای ↔ اینترنت همراه.\n\nحل نشد؟ با تصویر خطا به پشتیبانی پیام دهید.",
        "kb_app_t": "<b>برنامه باتون</b>\n\nبرای مک و ویندوز: {site}\nدر اولین اجرا دوره آزمایشی دارید. برای استفاده از اشتراک ربات در برنامه، از «اشتراک من» ← «کد برنامه» کد بگیرید و در برنامه وارد کنید.\n\nبرنامه گوشی به‌زودی؛ فعلاً هر کلاینت VLESS کار می‌کند.",
        "kb_ref_t": "<b>برنامه دعوت</b>\n\nدر بخش «دعوت از دوستان» لینک شخصی شما هست. دوستی که با آن بیاید ۹۰ روز رایگان می‌گیرد. وقتی اولین بار پرداخت کند، {days} روز به اشتراک شما اضافه می‌کنیم. تعداد دوستان محدود نیست.",
        "kb_pay_t": "<b>پرداخت و بازگشت وجه</b>\n\nپرداخت با Telegram Stars داخل همین چت انجام می‌شود. ستاره‌ها را می‌توانید از تنظیمات تلگرام بخرید. زمان به اشتراک فعلی اضافه می‌شود.\n\nمشکلی در پرداخت بود؟ /paysupport را بزنید، بررسی می‌کنیم و در صورت نیاز ستاره‌ها را برمی‌گردانیم.",
        "lang": "زبان را انتخاب کنید:",
        "lang_set": "انجام شد",
        "paysupport": "برای سؤال‌های پرداخت به پشتیبانی پیام دهید: {support}\nتاریخ و مبلغ پرداخت را بنویسید؛ بررسی می‌کنیم و در صورت نیاز ستاره‌ها را برمی‌گردانیم.",
        "terms": "اشتراک برای مدت انتخاب‌شده دسترسی VPN تا ۳ دستگاه می‌دهد. پرداخت با Telegram Stars است. اگر سرویس کار نکرد، از طریق /paysupport درخواست بازگشت وجه دهید. استفاده از سرویس برای کارهای غیرقانونی ممنوع است.",
        "error": "مشکلی پیش آمد. یک دقیقه دیگر دوباره تلاش کنید.",
        "bad_price": "قیمت تغییر کرده است، لطفاً خرید را از نو شروع کنید.",
        "btn_promo": "🎟 کد تخفیف",
        "promo_ask": "کد هدیه را در یک پیام بفرستید:",
        "promo_ok": "کد اعمال شد: <b>+{days} روز</b>. فعال تا <b>{date}</b>.",
        "promo_bad": "این کد وجود ندارد یا قبلاً استفاده شده است.",
    },
}


def tr(lang, key, **kw):
    s = T.get(lang, T["en"]).get(key) or T["en"].get(key) or T["ru"][key]
    return s.format(**kw) if kw else s


def pick_lang(code: str) -> str:
    code = (code or "").lower().split("-")[0]
    if code in LANGS:
        return code
    if code in ("be", "kk", "ky", "uz", "tg", "hy", "az", "ka"):
        return "ru"
    return "en"


# ---------------------------------------------------------------- Telegram и batond


class TgError(Exception):
    pass


def tg(method, **params):
    req = urllib.request.Request(
        f"https://api.telegram.org/bot{TG_TOKEN}/{method}",
        data=json.dumps(params).encode(),
        headers={"Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=75) as r:
            return json.load(r).get("result")
    except urllib.error.HTTPError as e:
        body = e.read().decode(errors="replace")
        raise TgError(f"{method} {e.code}: {body[:300]}")


def api(path, body=None, method=None):
    req = urllib.request.Request(
        API + path,
        data=json.dumps(body).encode() if body is not None else None,
        method=method or ("POST" if body is not None else "GET"),
        headers={"Authorization": "Bearer " + (SECRET if path.startswith("/bot/") else ADMIN_TOKEN),
                 "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=15) as r:
        return json.load(r)


BOT_USERNAME = ""
LANG_CACHE = {}
ANIM_ID = ""
MENU_ID = ""
CUR_PHOTO = False  # сообщение, из которого нажали кнопку, — с картинкой меню
AWAIT_PROMO = set()  # кто сейчас вводит промокод
BCAST = {}  # admin tg_id -> рассылка, ждущая подтверждения

# Готовая рассылка про новую версию приложения (/broadcast_update).
# Старые версии не умеют обновляться сами, поэтому один раз просим скачать вручную.
UPDATE_TEXT = {
    "ru": "Вышла новая версия БатонVPN для Mac и Windows.\n\n"
          "Скачайте её с сайта и установите поверх старой. Подписка и настройки сохранятся.\n\n"
          "Это нужно сделать один раз: дальше приложение будет обновляться само.",
    "uk": "Вийшла нова версія БатонVPN для Mac і Windows.\n\n"
          "Завантажте її з сайту й встановіть поверх старої. Підписка й налаштування збережуться.\n\n"
          "Це потрібно зробити один раз: далі застосунок оновлюватиметься сам.",
    "en": "A new version of BatonVPN for Mac and Windows is out.\n\n"
          "Download it from the website and install it over the old one. Your subscription and settings stay.\n\n"
          "You only need to do this once: after that the app updates itself.",
    "tr": "BatonVPN'in Mac ve Windows için yeni sürümü çıktı.\n\n"
          "Siteden indirip eskisinin üzerine kurun. Aboneliğiniz ve ayarlarınız korunur.\n\n"
          "Bunu yalnızca bir kez yapmanız gerekiyor: sonrasında uygulama kendini güncelleyecek.",
    "fa": "نسخهٔ جدید BatonVPN برای مک و ویندوز منتشر شد.\n\n"
          "آن را از سایت دانلود کنید و روی نسخهٔ قبلی نصب کنید. اشتراک و تنظیمات شما حفظ می‌شود.\n\n"
          "فقط یک بار لازم است: از این به بعد برنامه خودش به‌روز می‌شود.",
}
UPDATE_BTN = {"ru": "Скачать", "uk": "Завантажити", "en": "Download", "tr": "İndir", "fa": "دانلود"}


def user_lang(u: dict, view=None) -> str:
    tid = u["id"]
    if view is not None and view.get("lang"):
        LANG_CACHE[tid] = view["lang"]
    if tid not in LANG_CACHE:
        LANG_CACHE[tid] = pick_lang(u.get("language_code", ""))
    return LANG_CACHE[tid]


def fmt_date(iso_str: str) -> str:
    try:
        return datetime.fromisoformat(iso_str).strftime("%d.%m.%Y")
    except Exception:  # noqa
        return iso_str[:10]


def status(v, lang):
    if not v["active"]:
        return tr(lang, "st_off")
    return tr(lang, "st_trial" if v.get("trial") else "st_on", date=fmt_date(v["expires_at"]))


def btn(text, data=None, url=None):
    b = {"text": text}
    if url:
        b["url"] = url
    else:
        b["callback_data"] = data
    return b


def kb(*rows):
    return {"inline_keyboard": [list(r) for r in rows if r]}


def show(chat_id, msg_id, text, markup, edit=True):
    """Меняет текущее сообщение меню, а если нельзя — присылает новое.

    Если меню с картинкой, меняется подпись под ней (до 1024 символов)."""
    if edit and msg_id:
        try:
            if CUR_PHOTO:
                if len(text) <= 1024:
                    return tg("editMessageCaption", chat_id=chat_id, message_id=msg_id, caption=text,
                              parse_mode="HTML", reply_markup=markup)
                drop(chat_id, msg_id)
            else:
                return tg("editMessageText", chat_id=chat_id, message_id=msg_id, text=text,
                          parse_mode="HTML", reply_markup=markup, disable_web_page_preview=True)
        except TgError as e:
            if "message is not modified" in str(e):
                return None
    return tg("sendMessage", chat_id=chat_id, text=text, parse_mode="HTML",
              reply_markup=markup, disable_web_page_preview=True)


def drop(chat_id, msg_id):
    try:
        tg("deleteMessage", chat_id=chat_id, message_id=msg_id)
    except TgError:
        pass


def send_menu_photo(chat_id, text, markup):
    global MENU_ID
    try:
        r = tg("sendPhoto", chat_id=chat_id, photo=MENU_ID or MENU_IMG, caption=text,
               parse_mode="HTML", reply_markup=markup)
        ph = (r or {}).get("photo") or []
        MENU_ID = ph[-1]["file_id"] if ph else MENU_ID
        return r
    except TgError as e:
        log("menu photo:", e)
        MENU_ID = ""
        return show(chat_id, None, text, markup, edit=False)


# ---------------------------------------------------------------- экраны


def scr_welcome(chat_id, lang):
    markup = kb([btn(tr(lang, "btn_start"), "m")])
    global ANIM_ID
    try:
        r = tg("sendAnimation", chat_id=chat_id, animation=ANIM_ID or ANIM, caption=tr(lang, "welcome"),
               parse_mode="HTML", reply_markup=markup)
        anim = (r or {}).get("animation") or (r or {}).get("document") or {}
        ANIM_ID = anim.get("file_id") or ANIM_ID  # дальше Telegram не качает файл заново
        return
    except TgError as e:
        log("welcome animation:", e)
        ANIM_ID = ""
    try:
        tg("sendPhoto", chat_id=chat_id, photo=IMG, caption=tr(lang, "welcome"),
           parse_mode="HTML", reply_markup=markup)
    except TgError as e:
        log("welcome photo:", e)
        show(chat_id, None, tr(lang, "welcome"), markup, edit=False)


def scr_menu(chat_id, msg_id, lang, v, edit=True):
    rows = [
        [btn(tr(lang, "btn_sub"), "sub")],
        [btn(tr(lang, "btn_buy"), "buy")],
        [btn(tr(lang, "btn_ref"), "ref")],
        [btn(tr(lang, "btn_login"), "code"), btn(tr(lang, "btn_channel"), url=CHANNEL) if CHANNEL else None],
        [btn(tr(lang, "btn_about"), "about"), btn(tr(lang, "btn_help"), "help")],
        [btn(tr(lang, "btn_lang"), "lang")],
    ]
    rows = [[b for b in r if b] for r in rows]
    text, markup = tr(lang, "menu", status=status(v, lang)), kb(*rows)
    if CUR_PHOTO and msg_id and edit:
        return show(chat_id, msg_id, text, markup)
    if msg_id and edit:
        drop(chat_id, msg_id)  # текстовое сообщение меняем на меню с картинкой
    send_menu_photo(chat_id, text, markup)


def scr_sub(chat_id, msg_id, lang, v):
    text = tr(lang, "sub", status=status(v, lang), left=v["seconds_left"] // 86400,
              devices=v["devices"], max=v["max_devices"])
    show(chat_id, msg_id, text, kb(
        [btn(tr(lang, "btn_link"), "link"), btn(tr(lang, "btn_keys"), "keys")],
        [btn(tr(lang, "btn_code"), "code")],
        [btn(tr(lang, "btn_extend"), "buy"), btn(tr(lang, "btn_howto"), "kb:setup")],
        [btn(tr(lang, "btn_menu"), "m")],
    ))


def back(lang, to="sub"):
    return kb([btn(tr(lang, "btn_back"), to), btn(tr(lang, "btn_menu"), "m")])


def scr_link(chat_id, msg_id, lang, v):
    if not v["active"]:
        return show(chat_id, msg_id, tr(lang, "keys_none"), kb([btn(tr(lang, "btn_buy"), "buy")], [btn(tr(lang, "btn_menu"), "m")]))
    show(chat_id, msg_id, tr(lang, "link", url=html.escape(v["sub_url"])), back(lang))


def scr_keys(chat_id, msg_id, lang, v):
    links = [s for s in v["servers"] if s.get("link")]
    if not links:
        return show(chat_id, msg_id, tr(lang, "keys_none"), kb([btn(tr(lang, "btn_buy"), "buy")], [btn(tr(lang, "btn_menu"), "m")]))
    keys = "\n\n".join(f"<b>{html.escape(s['name'])}</b>\n<code>{html.escape(s['link'])}</code>" for s in links)
    show(chat_id, msg_id, tr(lang, "keys", keys=keys), back(lang))


def scr_code(chat_id, msg_id, lang, uid, v):
    c = api("/bot/code", {"tg_id": uid})
    show(chat_id, msg_id, tr(lang, "code", code=c["code"], min=c["minutes"], max=v["max_devices"], site=SITE), back(lang))


def scr_tariff(chat_id, msg_id, lang):
    show(chat_id, msg_id, tr(lang, "tariff", devices=3), kb(
        [btn(tr(lang, "btn_plan", devices=3), "pl:" + PLAN)],
        [btn(tr(lang, "btn_promo"), "promo"), btn(tr(lang, "btn_menu"), "m")],
    ))


def scr_period(chat_id, msg_id, lang):
    rows = []
    base = PRICES.get(1, (0, 0))[0]
    for m, (stars, _rub) in sorted(PRICES.items()):
        label = f"{tr(lang, 'm%d' % m)} · ⭐ {stars}"
        if base and m > 1:
            save = round(100 - stars * 100 / (base * m))
            if save > 0:
                label += f"  −{save}%"
        rows.append([btn(label, f"pe:{PLAN}:{m}")])
    rows.append([btn(tr(lang, "btn_back"), "buy"), btn(tr(lang, "btn_menu"), "m")])
    show(chat_id, msg_id, tr(lang, "period"), kb(*rows))


def scr_method(chat_id, msg_id, lang, months, v):
    stars, rub = PRICES[months]
    text = tr(lang, "method", period=tr(lang, "m%d" % months), stars=stars, rub=rub)
    rows = [[btn(tr(lang, "btn_stars"), f"st:{PLAN}:{months}")]]
    if PAY_URL:
        rows.append([btn(tr(lang, "btn_card"), url=PAY_URL.replace("{token}", v["token"]))])
    rows.append([btn(tr(lang, "btn_back"), "pl:" + PLAN), btn(tr(lang, "btn_menu"), "m")])
    show(chat_id, msg_id, text, kb(*rows))


def send_invoice(chat_id, lang, months):
    stars, _ = PRICES[months]
    period = tr(lang, "m%d" % months)
    tg("sendInvoice", chat_id=chat_id,
       title=tr(lang, "inv_title", period=period)[:32],
       description=tr(lang, "inv_desc", period=period, devices=3)[:255],
       payload=f"sub:{PLAN}:{months}:{stars}",
       currency="XTR",
       prices=[{"label": period, "amount": stars}])


def scr_ref(chat_id, msg_id, lang, uid, v):
    link = f"https://t.me/{BOT_USERNAME}?start=ref_{uid}"
    share = "https://t.me/share/url?" + urllib.parse.urlencode({"url": link, "text": tr(lang, "share")})
    show(chat_id, msg_id, tr(lang, "ref", days=int(v["ref_days"]), link=link, count=v["ref_count"], paid=v["ref_paid"]),
         kb([btn(tr(lang, "btn_share"), url=share)], [btn(tr(lang, "btn_menu"), "m")]))


def scr_help(chat_id, msg_id, lang):
    rows = [[btn(tr(lang, "kb_" + k), "kb:" + k)] for k in ("setup", "trouble", "app", "ref", "pay")]
    if SUPPORT:
        rows.append([btn(tr(lang, "btn_support"), url=SUPPORT)])
    rows.append([btn(tr(lang, "btn_menu"), "m")])
    show(chat_id, msg_id, tr(lang, "help"), kb(*rows))


def scr_article(chat_id, msg_id, lang, key, v):
    text = tr(lang, f"kb_{key}_t", site=SITE, days=int(v.get("ref_days", 30)))
    rows = []
    if SUPPORT and key in ("trouble", "pay"):
        rows.append([btn(tr(lang, "btn_support"), url=SUPPORT)])
    rows.append([btn(tr(lang, "btn_back"), "help"), btn(tr(lang, "btn_menu"), "m")])
    show(chat_id, msg_id, text, kb(*rows))


def scr_lang(chat_id, msg_id, lang):
    items = [btn(("• " if l == lang else "") + LANG_NAMES[l], "lg:" + l) for l in LANGS]
    rows = [items[i:i + 2] for i in range(0, len(items), 2)]
    rows.append([btn(tr(lang, "btn_menu"), "m")])
    show(chat_id, msg_id, tr(lang, "lang"), kb(*rows))


# ---------------------------------------------------------------- оплаты


def load_pending():
    try:
        with open(PENDING_PATH, encoding="utf-8") as f:
            return json.load(f)
    except Exception:  # noqa
        return []


def save_pending(items):
    os.makedirs(os.path.dirname(PENDING_PATH) or ".", exist_ok=True)
    tmp = PENDING_PATH + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(items, f)
    os.replace(tmp, PENDING_PATH)


def apply_payment(p) -> bool:
    """Продлевает доступ в batond и пишет пользователю. False — повторить позже."""
    try:
        v = api("/bot/paid", {"tg_id": p["tg_id"], "days": p["days"], "amount": p["amount"], "charge_id": p["charge_id"]})
    except Exception as e:  # noqa
        log("paid -> batond failed:", repr(e))
        return False
    lang = p.get("lang", "ru")
    try:
        tg("sendMessage", chat_id=p["chat_id"], parse_mode="HTML", text=tr(lang, "paid", date=fmt_date(v["expires_at"])),
           reply_markup=kb([btn(tr(lang, "btn_sub"), "sub")], [btn(tr(lang, "btn_menu"), "m")]))
    except Exception as e:  # noqa
        log("paid message:", repr(e))
    if v.get("duplicate"):
        return True
    ref = v.get("ref_rewarded")
    if ref:
        try:
            rv = api(f"/bot/user?tg_id={ref}")
            rl = rv.get("lang") or "ru"
            tg("sendMessage", chat_id=ref, parse_mode="HTML",
               text=tr(rl, "ref_bonus", days=int(rv["ref_days"]), date=fmt_date(rv["expires_at"])))
        except Exception as e:  # noqa
            log("ref notify:", repr(e))
    for a in ADMINS:
        try:
            tg("sendMessage", chat_id=a, text=f"💰 Оплата: {p['amount']}, {p['days']} дн., tg {p['tg_id']}\ncharge: {p['charge_id']}")
        except Exception:  # noqa
            pass
    return True


def retry_pending():
    items = load_pending()
    if not items:
        return
    left = [p for p in items if not apply_payment(p)]
    if len(left) != len(items):
        save_pending(left)


def on_pre_checkout(pcq):
    ok, err = False, tr(user_lang(pcq["from"]), "bad_price")
    try:
        _, plan, months, stars = pcq["invoice_payload"].split(":")
        months, stars = int(months), int(stars)
        ok = (plan == PLAN and months in PRICES and PRICES[months][0] == stars
              and pcq["currency"] == "XTR" and pcq["total_amount"] == stars)
    except Exception:  # noqa
        ok = False
    if ok:
        tg("answerPreCheckoutQuery", pre_checkout_query_id=pcq["id"], ok=True)
    else:
        tg("answerPreCheckoutQuery", pre_checkout_query_id=pcq["id"], ok=False, error_message=err)


def on_paid(msg):
    sp = msg["successful_payment"]
    _, _plan, months, _stars = sp["invoice_payload"].split(":")
    months = int(months)
    p = {
        "tg_id": msg["from"]["id"],
        "chat_id": msg["chat"]["id"],
        "days": DAYS.get(months, months * 30),
        "amount": f"{sp['total_amount']} XTR",
        "charge_id": sp["telegram_payment_charge_id"],
        "lang": user_lang(msg["from"]),
    }
    log("payment", p["tg_id"], p["amount"], p["charge_id"])
    if not apply_payment(p):
        items = load_pending()
        items.append(p)
        save_pending(items)
        tg("sendMessage", chat_id=p["chat_id"], text=tr(p["lang"], "paid_later"))


# ---------------------------------------------------------------- обработка


def user_view(u, ref=None):
    return api("/bot/user", {"tg_id": u["id"], "lang": "", "ref": ref})


def redeem_promo(chat_id, lang, tg_id, code):
    try:
        r = api("/bot/redeem", {"tg_id": tg_id, "code": code[:32]})
        out = tr(lang, "promo_ok", days=f"{r['bonus_days']:g}", date=fmt_date(r["expires_at"]))
    except Exception:  # noqa
        out = tr(lang, "promo_bad")
    return show(chat_id, None, out, kb([btn(tr(lang, "btn_sub"), "sub")], [btn(tr(lang, "btn_menu"), "m")]), edit=False)


def on_message(msg):
    global CUR_PHOTO
    CUR_PHOTO = False
    if "successful_payment" in msg:
        return on_paid(msg)
    u = msg.get("from") or {}
    if not u or msg["chat"]["type"] != "private":
        return
    chat_id = msg["chat"]["id"]
    text = (msg.get("text") or "").strip()
    cmd, _, arg = text.partition(" ")
    cmd = cmd.split("@")[0].lower()

    if cmd == "/start":
        ref = arg[4:] if arg.startswith("ref_") else None
        v = user_view(u, ref)
        lang = user_lang(u, v)
        # t.me/<бот>?start=promo_<код>: промокод из кнопки партнёра (klinch.app) активируется сразу
        if arg.startswith("promo_"):
            return redeem_promo(chat_id, lang, u["id"], arg[6:])
        if arg == "login":
            return scr_code(chat_id, None, lang, u["id"], v)
        if arg == "buy":
            return scr_tariff(chat_id, None, lang)
        return scr_welcome(chat_id, lang)
    v = user_view(u)
    lang = user_lang(u, v)
    if u["id"] in AWAIT_PROMO and text and not text.startswith("/"):
        AWAIT_PROMO.discard(u["id"])
        return redeem_promo(chat_id, lang, u["id"], text)
    AWAIT_PROMO.discard(u["id"])
    if cmd == "/paysupport":
        return show(chat_id, None, tr(lang, "paysupport", support=SUPPORT or SITE), None, edit=False)
    if cmd == "/terms":
        return show(chat_id, None, tr(lang, "terms"), None, edit=False)
    if cmd == "/buy":
        return scr_tariff(chat_id, None, lang)
    if cmd == "/help":
        return scr_help(chat_id, None, lang)
    if cmd == "/lang":
        return scr_lang(chat_id, None, lang)
    if u["id"] in ADMINS and cmd in ("/stats", "/code", "/refund"):
        return admin_cmd(chat_id, cmd, arg)
    if u["id"] in ADMINS and cmd in ("/broadcast", "/broadcast_update"):
        return broadcast_prepare(chat_id, u["id"], cmd, text.partition(" ")[2].strip())
    scr_menu(chat_id, None, lang, v, edit=False)


def admin_cmd(chat_id, cmd, arg):
    a = arg.split()
    try:
        if cmd == "/stats":
            out = json.dumps(api("/admin/stats"), ensure_ascii=False)
        elif cmd == "/code":
            days = float(a[0]) if a else 30
            uses = int(a[1]) if len(a) > 1 else 1
            out = f"Код на {days:g} дн., {uses} акт.: <code>{api('/admin/code', {'days': days, 'uses': uses})['code']}</code>"
        else:  # /refund <user_id> <charge_id>
            tg("refundStarPayment", user_id=int(a[0]), telegram_payment_charge_id=a[1])
            out = "Звёзды возвращены. Срок подписки не уменьшен — при необходимости поправьте вручную."
    except Exception as e:  # noqa
        out = "Ошибка: " + html.escape(str(e))[:300] + "\n/stats · /code [дни] [активаций] · /refund user_id charge_id"
    tg("sendMessage", chat_id=chat_id, text=out, parse_mode="HTML")


def _bcast_msg(b, lang):
    """Текст и кнопка рассылки на языке получателя."""
    if b["preset"]:
        lang = lang if lang in UPDATE_TEXT else "ru"
        return UPDATE_TEXT[lang], kb([btn(UPDATE_BTN[lang], url=SITE)])
    return b["text"], None


def broadcast_prepare(chat_id, admin_id, cmd, text):
    """Показывает админу, как будет выглядеть рассылка, и ждёт подтверждения."""
    if cmd == "/broadcast" and not text:
        return tg("sendMessage", chat_id=chat_id,
                  text="/broadcast текст — разослать всем пользователям бота\n"
                       "/broadcast_update — готовый текст про новую версию приложения (на языке каждого)")
    try:
        users = api("/admin/tg-users")["users"]
    except Exception as e:  # noqa
        return tg("sendMessage", chat_id=chat_id, text="Не получил список: " + str(e)[:200])
    b = {"preset": cmd == "/broadcast_update", "text": text, "users": users}
    BCAST[admin_id] = b
    body, markup = _bcast_msg(b, LANG_CACHE.get(admin_id, "ru"))
    tg("sendMessage", chat_id=chat_id, text=body, reply_markup=markup)
    tg("sendMessage", chat_id=chat_id, text=f"Так увидят. Отправить {len(users)} пользователям?",
       reply_markup=kb([btn(f"Отправить ({len(users)})", "bc:go"), btn("Отмена", "bc:no")]))


def broadcast_run(chat_id, b):
    sent = failed = 0
    for u in b["users"]:
        body, markup = _bcast_msg(b, u.get("lang") or "")
        try:
            tg("sendMessage", chat_id=u["tg_id"], text=body, reply_markup=markup)
            sent += 1
        except Exception:  # noqa — заблокировал бота, удалил аккаунт
            failed += 1
        time.sleep(0.05)  # лимит Telegram ~30 сообщений в секунду
    log("broadcast:", sent, "sent,", failed, "failed")
    tg("sendMessage", chat_id=chat_id, text=f"Рассылка готова: доставлено {sent}, не дошло {failed}.")


def on_callback(cq):
    u = cq["from"]
    data = cq.get("data", "")
    msg = cq.get("message") or {}
    chat_id = msg.get("chat", {}).get("id", u["id"])
    mid = msg.get("message_id")
    # приветствие с анимацией и счёт не трогаем, меню с картинкой меняем подписью
    global CUR_PHOTO
    CUR_PHOTO = "photo" in msg
    can_edit = "animation" not in msg and "invoice" not in msg and "document" not in msg
    mid_e = mid if can_edit else None
    try:
        tg("answerCallbackQuery", callback_query_id=cq["id"])
    except Exception:  # noqa
        pass
    if data != "promo":
        AWAIT_PROMO.discard(u["id"])
    if data in ("bc:go", "bc:no") and u["id"] in ADMINS:
        b = BCAST.pop(u["id"], None)
        if data == "bc:no" or not b:
            return show(chat_id, mid_e, "Рассылка отменена." if b else "Нечего отправлять.", None)
        show(chat_id, mid_e, f"Отправляю {len(b['users'])} пользователям…", None)
        threading.Thread(target=broadcast_run, args=(chat_id, b), daemon=True).start()
        return
    v = user_view(u)
    lang = user_lang(u, v)
    if data == "m":
        return scr_menu(chat_id, mid_e, lang, v, edit=can_edit)
    if data == "sub":
        return scr_sub(chat_id, mid_e, lang, v)
    if data == "link":
        return scr_link(chat_id, mid_e, lang, v)
    if data == "keys":
        return scr_keys(chat_id, mid_e, lang, v)
    if data == "code":
        return scr_code(chat_id, mid_e, lang, u["id"], v)
    if data == "buy":
        return scr_tariff(chat_id, mid_e, lang)
    if data.startswith("pl:"):
        return scr_period(chat_id, mid_e, lang)
    if data.startswith("pe:"):
        m = int(data.split(":")[2])
        if m in PRICES:
            return scr_method(chat_id, mid_e, lang, m, v)
    if data.startswith("st:"):
        m = int(data.split(":")[2])
        if m in PRICES:
            return send_invoice(chat_id, lang, m)
    if data == "promo":
        AWAIT_PROMO.add(u["id"])
        return show(chat_id, mid_e, tr(lang, "promo_ask"), kb([btn(tr(lang, "btn_back"), "buy")]))
    if data == "ref":
        return scr_ref(chat_id, mid_e, lang, u["id"], v)
    if data == "about":
        return show(chat_id, mid_e, tr(lang, "about", site=SITE), kb([btn(tr(lang, "btn_menu"), "m")]))
    if data == "help":
        return scr_help(chat_id, mid_e, lang)
    if data.startswith("kb:"):
        key = data[3:]
        if key in ("setup", "trouble", "app", "ref", "pay"):
            return scr_article(chat_id, mid_e, lang, key, v)
    if data == "lang":
        return scr_lang(chat_id, mid_e, lang)
    if data.startswith("lg:") and data[3:] in LANGS:
        lang = data[3:]
        LANG_CACHE[u["id"]] = lang
        api("/bot/lang", {"tg_id": u["id"], "lang": lang})
        return scr_menu(chat_id, mid_e, lang, v, edit=can_edit)
    scr_menu(chat_id, None, lang, v, edit=False)


def handle(upd):
    try:
        if "pre_checkout_query" in upd:
            return on_pre_checkout(upd["pre_checkout_query"])
        if "callback_query" in upd:
            return on_callback(upd["callback_query"])
        if "message" in upd:
            return on_message(upd["message"])
    except Exception:  # noqa
        log("update error:", traceback.format_exc()[-800:])
        chat = (upd.get("message") or (upd.get("callback_query") or {}).get("message") or {}).get("chat", {})
        frm = (upd.get("message") or upd.get("callback_query") or {}).get("from") or {}
        if chat.get("id"):
            try:
                tg("sendMessage", chat_id=chat["id"], text=tr(LANG_CACHE.get(frm.get("id"), "ru"), "error"))
            except Exception:  # noqa
                pass


def setup():
    global BOT_USERNAME
    BOT_USERNAME = tg("getMe")["username"]
    for lang in LANGS:
        cmds = [
            {"command": "start", "description": tr(lang, "btn_start").split(" ", 1)[1]},
            {"command": "buy", "description": tr(lang, "btn_buy").split(" ", 1)[1]},
            {"command": "help", "description": tr(lang, "btn_help").split(" ", 1)[1]},
            {"command": "lang", "description": tr(lang, "btn_lang").split(" ", 1)[1]},
            {"command": "paysupport", "description": tr(lang, "kb_pay").split(" ", 1)[1]},
        ]
        try:
            tg("setMyCommands", commands=cmds, **({} if lang == "en" else {"language_code": lang}))
        except TgError as e:
            log("setMyCommands", lang, e)
    log("bot @" + BOT_USERNAME, "started, prices:", PRICES)


def main():
    if not TG_TOKEN or not SECRET:
        print("нужны BATON_TG_TOKEN и BATON_BOT_SECRET", file=sys.stderr)
        sys.exit(2)
    while True:
        try:
            setup()
            break
        except Exception as e:  # noqa
            log("setup error:", repr(e))
            time.sleep(10)
    offset = 0
    while True:
        try:
            retry_pending()
            updates = tg("getUpdates", offset=offset, timeout=50,
                         allowed_updates=["message", "callback_query", "pre_checkout_query"]) or []
            for upd in updates:
                offset = upd["update_id"] + 1
                handle(upd)
        except Exception as e:  # noqa
            log("poll error:", repr(e))
            time.sleep(3)


if __name__ == "__main__":
    main()
