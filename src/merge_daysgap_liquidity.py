import pandas as pd
import os
from pathlib import Path
from absl import app, flags
import utils
import numpy as np

script_name = Path(__file__).stem
logger = utils.setup_logging(script_name)
FLAGS = flags.FLAGS

flags.DEFINE_string('input_daysgap', None, 'Path to daysgpa file')
flags.DEFINE_string('input_liquidity', None, 'Path to daily liquidity folder')
flags.DEFINE_string('output_file', None, 'Path to output')

def main(argv):
    # read daysgap data
    logger.info(f"reading file: {FLAGS.input_daysgap}")
    df_daysgap = pd.read_excel(FLAGS.input_daysgap)

    # read daily liquidity data
    logger.info(f"reading folder: {FLAGS.input_liquidity}")
    csv_files = list(Path(FLAGS.input_liquidity).glob('*.csv'))
    if not csv_files:
        logger.warning(f"No CSV files found in {FLAGS.input_liquidity}")
        return 
    df_liquidity = pd.concat([pd.read_csv(f) for f in csv_files], ignore_index=True)

    # merge liqudity data with daysgap data
    logger.info("merging...")
    df_merged = pd.merge(df_daysgap, df_liquidity, on='token_name', how='right')

    df_merged = df_merged.replace(np.nan, '.')
    # output
    os.makedirs(os.path.dirname(FLAGS.output_file), exist_ok=True)
    df_merged.to_csv(FLAGS.output_file, index=False)
    logger.info(f"file created: {FLAGS.output_file}")

if __name__ == "__main__":
    app.run(main)