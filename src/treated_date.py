# treated_date.py
import polars as pl
import pandas_market_calendars as mcal
from datetime import time

class TradingDateProcessor:
    def __init__(self, start_date: str = '2020-01-01', end_date: str = '2026-12-31'):
        """
        Initialize the processor by pre-generating a trading calendar lookup table.
        """
        print(f"Initializing Trading Calendar from {start_date} to {end_date}...")
        
        # 1. Get valid trading days from NYSE calendar
        nyse = mcal.get_calendar('NYSE')
        schedule = nyse.schedule(start_date=start_date, end_date=end_date)
        
        trading_days = pl.DataFrame({
            "trading_date": pl.Series(schedule.index).cast(pl.Date)
        })

        # 2. Generate a full continuous calendar (including weekends)
        # Use eager evaluation here as the calendar is small and needed for the join map
        full_range = pl.date_range(
            start=pl.date(int(start_date[:4]), 1, 1),
            end=pl.date(int(end_date[:4]), 12, 31),
            interval="1d",
            eager=True
        ).alias("calendar_date")

        # 3. Create Backward Fill Map
        # If a date is not a trading day (e.g., Saturday), map it to the NEXT trading day (Monday).
        # We use 'backward' fill on the joined trading_date column.
        self.date_map_lazy = (
            pl.DataFrame({"calendar_date": full_range})
            .join(
                trading_days, 
                left_on="calendar_date", 
                right_on="trading_date", 
                how="left",
                coalesce=False  # <---【关键修复】强制保留 trading_date 列
            )
            .with_columns(
                pl.col("trading_date").fill_null(strategy="backward").alias("assigned_trading_date")
            )
            .select(["calendar_date", "assigned_trading_date"])
            .lazy() 
        )

        
    def process_column(self, lazy_df: pl.LazyFrame, time_col_et: str, output_date_col: str) -> pl.LazyFrame:
        """
        Generate a trading date column based on an ET time column.
        Rule: Time >= 16:00 ET counts as the next trading day.
        """
        cutoff_time = time(16, 0, 0)

        # Step 1: Determine the "Base Date" (Raw date offset)
        df_with_base = lazy_df.with_columns(
            pl.when(pl.col(time_col_et).dt.time() < cutoff_time)
            .then(pl.col(time_col_et).dt.date())
            .otherwise(pl.col(time_col_et).dt.date().dt.offset_by("1d"))
            .alias("__temp_base_date")
        )

        # Step 2: Map Base Date to valid Trading Date
        return (
            df_with_base
            .join(
                self.date_map_lazy, 
                left_on="__temp_base_date", 
                right_on="calendar_date", 
                how="left"
            )
            .rename({"assigned_trading_date": output_date_col})
            .drop("__temp_base_date")
        )