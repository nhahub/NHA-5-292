import duckdb
import pandas as pd
import streamlit as st

st.set_page_config(page_title="NYC 311 Data Assistant", layout="wide")
st.title("NYC 311 Interactive Data Assistant")
st.caption("مساعد تحليلي تفاعلي لبيانات بلاغات NYC 311 باستخدام DuckDB و SQL")

PARQUET_PATH = "cleaned_data.parquet"
DUCKDB_PATH = "nyc_311_graduation.duckdb"


@st.cache_resource
def get_connection():
    con = duckdb.connect()
    try:
        db = duckdb.connect(DUCKDB_PATH, read_only=True)
        tables = [r[0] for r in db.execute("SHOW TABLES").fetchall()]
        db.close()
        if tables:
            con.execute(
                f"CREATE OR REPLACE VIEW complaints AS SELECT * FROM duckdb_scan('{DUCKDB_PATH}', '{tables[0]}')"
            )
            return con, f"DuckDB ({DUCKDB_PATH} -> {tables[0]})"
    except Exception:
        pass

    con.execute(f"CREATE OR REPLACE VIEW complaints AS SELECT * FROM read_parquet('{PARQUET_PATH}')")
    return con, f"Parquet ({PARQUET_PATH})"


@st.cache_data
def get_columns(_con):
    return [r[0] for r in _con.execute("DESCRIBE complaints").fetchall()]


@st.cache_data
def get_boroughs(_con):
    try:
        rows = _con.execute(
            """
            SELECT DISTINCT TRIM(borough) AS b
            FROM complaints
            WHERE borough IS NOT NULL AND TRIM(borough) <> ''
            ORDER BY b
            """
        ).fetchall()
        return [r[0] for r in rows]
    except Exception:
        return []


con, source_label = get_connection()
columns = get_columns(con)
boroughs = get_boroughs(con)

with st.sidebar:
    st.header("إعدادات وأزرار سريعة")
    st.info(f"المصدر النشط:\n{source_label}")

    quick_questions = [
        "كم إجمالي عدد البلاغات؟",
        "أكثر 10 أنواع شكاوى (complaint_type)",
        "توزيع البلاغات حسب المنطقة (borough)",
        "أكثر 10 جهات (agency) استلاماً للبلاغات",
        "الاتجاه الشهري للبلاغات",
        "متوسط وقت الإغلاق بالساعات حسب المنطقة",
    ]

    st.subheader("أسئلة جاهزة للعرض")
    selected_quick = None
    for q in quick_questions:
        if st.button(q, use_container_width=True):
            selected_quick = q

    if st.button("مسح سجل المحادثة", use_container_width=True):
        st.session_state.messages = []
        st.rerun()

with st.expander("عرض الأعمدة المتاحة في الجدول (complaints)"):
    schema_df = con.execute("DESCRIBE complaints").df()
    st.dataframe(schema_df, use_container_width=True)


def detect_borough(text: str):
    lower_t = text.lower()
    for b in boroughs:
        if b and b.lower() in lower_t:
            return b
    aliases = {
        "بروكلين": "BROOKLYN",
        "مانهاتن": "MANHATTAN",
        "كوينز": "QUEENS",
        "برونكس": "BRONX",
        "ذا برونكس": "BRONX",
        "ستاتن": "STATEN ISLAND",
        "ستاتن ايلاند": "STATEN ISLAND",
        "ستاتن أيلاند": "STATEN ISLAND",
    }
    for ar_name, en_name in aliases.items():
        if ar_name in text:
            for b in boroughs:
                if en_name in b.upper():
                    return b
            return en_name
    return None


def build_sql_from_prompt(prompt_text: str):
    cleaned = prompt_text.strip()
    lower = cleaned.lower()

    # 1. كويري SQL مباشر
    if lower.startswith("select") or lower.startswith("with"):
        return cleaned, "تنفيذ كويري SQL مباشر كما كتبته.", None, None

    matched_borough = detect_borough(cleaned)
    borough_filter = ""
    if matched_borough:
        safe_b = matched_borough.replace("'", "''")
        borough_filter = f" WHERE UPPER(TRIM(borough)) = UPPER('{safe_b}')"

    # 2. أكثر شكوى في منطقة معينة أو بشكل عام
    if any(k in lower for k in ["complaint", "شكوى", "شكاوى", "بلاغ", "بلاغات", "نوع", "types", "top"]):
        if matched_borough or any(k in lower for k in ["اكتر", "أكثر", "top", "most", "اشهر", "أشهر"]):
            where_clause = (
                f"WHERE complaint_type IS NOT NULL AND TRIM(complaint_type) <> ''"
                + (f" AND UPPER(TRIM(borough)) = UPPER('{matched_borough.replace(chr(39), chr(39)*2)}')" if matched_borough else "")
            )
            sql = f"""
            SELECT
                complaint_type,
                COUNT(*) AS total_complaints
            FROM complaints
            {where_clause}
            GROUP BY complaint_type
            ORDER BY total_complaints DESC
            LIMIT 10
            """
            title_txt = f"أكثر 10 أنواع شكاوى في {matched_borough}" if matched_borough else "أكثر 10 أنواع شكاوى إجمالاً"
            return sql.strip(), title_txt, "complaint_type", "total_complaints"

    # 3. توزيع البلاغات حسب المنطقة
    if any(k in lower for k in ["borough", "منطقة", "مناطق", "حي", "أحياء", "توزيع"]):
        sql = """
        SELECT
            COALESCE(NULLIF(TRIM(borough), ''), 'UNSPECIFIED') AS borough,
            COUNT(*) AS total_complaints
        FROM complaints
        GROUP BY 1
        ORDER BY total_complaints DESC
        """
        return sql.strip(), "توزيع البلاغات حسب المناطق (borough)", "borough", "total_complaints"

    # 4. الجهات المسؤولة
    if any(k in lower for k in ["agency", "جهة", "جهات", "هيئة", "هيئات", "agency_name"]):
        sql = f"""
        SELECT
            agency,
            ANY_VALUE(agency_name) AS agency_name,
            COUNT(*) AS total_complaints
        FROM complaints
        WHERE agency IS NOT NULL AND TRIM(agency) <> ''
        {("AND UPPER(TRIM(borough)) = UPPER('" + matched_borough.replace("'", "''") + "')" if matched_borough else "")}
        GROUP BY agency
        ORDER BY total_complaints DESC
        LIMIT 10
        """
        return sql.strip(), "أكثر 10 جهات استلاماً للبلاغات", "agency", "total_complaints"

    # 5. الاتجاه الشهري / الزمني
    if any(k in lower for k in ["شهر", "شهري", "month", "monthly", "trend", "زمني", "سنة", "سنوي", "year"]):
        if "created_date" in columns:
            sql = f"""
            SELECT
                DATE_TRUNC('month', CAST(created_date AS TIMESTAMP)) AS month_start,
                COUNT(*) AS total_complaints
            FROM complaints
            WHERE created_date IS NOT NULL
            {("AND UPPER(TRIM(borough)) = UPPER('" + matched_borough.replace("'", "''") + "')" if matched_borough else "")}
            GROUP BY 1
            ORDER BY 1
            """
            return sql.strip(), "الاتجاه الشهري للبلاغات حسب تاريخ الإنشاء", "month_start", "total_complaints"

    # 6. متوسط وقت الإغلاق
    if any(k in lower for k in ["إغلاق", "اغلاق", "close", "closed", "resolution", "وقت", "ساعة", "ساعات", "مدة"]):
        if "created_date" in columns and "closed_date" in columns:
            group_col = "COALESCE(NULLIF(TRIM(borough), ''), 'UNSPECIFIED')"
            sql = f"""
            SELECT
                {group_col} AS borough,
                COUNT(*) AS closed_cases,
                ROUND(AVG(EPOCH(CAST(closed_date AS TIMESTAMP) - CAST(created_date AS TIMESTAMP)) / 3600.0), 2) AS avg_resolution_hours
            FROM complaints
            WHERE created_date IS NOT NULL
              AND closed_date IS NOT NULL
              AND CAST(closed_date AS TIMESTAMP) >= CAST(created_date AS TIMESTAMP)
            GROUP BY 1
            ORDER BY avg_resolution_hours DESC
            """
            return sql.strip(), "متوسط وقت الإغلاق بالساعات حسب المنطقة", "borough", "avg_resolution_hours"

    # 7. إجمالي العدد / الكم
    if any(k in lower for k in ["كم", "عدد", "إجمالي", "اجمالي", "count", "total", "rows"]):
        sql = f"""
        SELECT COUNT(*) AS total_complaints
        FROM complaints
        {borough_filter}
        """
        title_txt = f"إجمالي البلاغات في {matched_borough}" if matched_borough else "إجمالي عدد البلاغات في الداتا"
        return sql.strip(), title_txt, None, None

    # 8. افتراضي: عينة من البيانات
    sql = f"SELECT * FROM complaints{borough_filter} LIMIT 20"
    return sql.strip(), "عرض عينة من السجلات (أول 20 صف)", None, None


if "messages" not in st.session_state:
    st.session_state.messages = []

for msg in st.session_state.messages:
    with st.chat_message(msg["role"]):
        st.markdown(msg["content"])
        if "sql" in msg:
            st.code(msg["sql"], language="sql")
        if "df" in msg and not msg["df"].empty:
            st.dataframe(msg["df"], use_container_width=True)
        if msg.get("chart_x") and msg.get("chart_y") and not msg["df"].empty:
            chart_df = msg["df"].set_index(msg["chart_x"])[[msg["chart_y"]]]
            st.bar_chart(chart_df)

user_prompt = selected_quick or st.chat_input(
    "اسأل بالعربي أو الإنجليزي (مثال: إيه أكتر شكوى في Brooklyn؟ أو متوسط وقت الإغلاق)..."
)

if user_prompt:
    st.session_state.messages.append({"role": "user", "content": user_prompt})
    with st.chat_message("user"):
        st.markdown(user_prompt)

    sql_query, summary_title, chart_x, chart_y = build_sql_from_prompt(user_prompt)

    try:
        result_df = con.execute(sql_query).df()
        reply_text = f"**{summary_title}** — تم تنفيذ الاستعلام وإرجاع `{len(result_df)}` صف."

        with st.chat_message("assistant"):
            st.markdown(reply_text)
            st.code(sql_query, language="sql")
            st.dataframe(result_df, use_container_width=True)
            if chart_x and chart_y and chart_x in result_df.columns and chart_y in result_df.columns and not result_df.empty:
                st.bar_chart(result_df.set_index(chart_x)[[chart_y]])

        st.session_state.messages.append(
            {
                "role": "assistant",
                "content": reply_text,
                "sql": sql_query,
                "df": result_df,
                "chart_x": chart_x,
                "chart_y": chart_y,
            }
        )
    except Exception as e:
        err_text = f"حصل خطأ أثناء تنفيذ الاستعلام: {e}"
        with st.chat_message("assistant"):
            st.error(err_text)
        st.session_state.messages.append({"role": "assistant", "content": err_text})