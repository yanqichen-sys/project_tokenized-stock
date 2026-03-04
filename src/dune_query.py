from absl import app, flags
from pathlib import Path
import pandas as pd
import os
from dune_client.client import DuneClient
import utils

# Get logger and flags from utils
script_name = Path(__file__).stem # Automatically get script name from filename
logger = utils.setup_logging(script_name)
FLAGS = flags.FLAGS

# Define flags
flags.DEFINE_string('output', None, 'Output file path')

# '5429585': fetch data from https://dune.com/growthepie/robinhood-stock
flags.DEFINE_string('query_id', '5429585', 'Dune query ID')

def main(argv):
    """Main function for collecting data from Dune"""
    logger.info(f"Starting data collection from dune.com: query ID={FLAGS.query_id}")
    
    # Initialize Dune client
    dune = DuneClient(os.getenv('DUNE_API_KEY', 'pQ0ycKjwzWCs1BSedRJ6S11HyctMqfhy'))
    
    # Execute query and save results
    query_result = dune.get_latest_result(FLAGS.query_id)
    df = pd.DataFrame(query_result.result.rows)
    
    df.to_csv(FLAGS.output, index=False, encoding='utf-8')
    logger.info(f"Data saved: {FLAGS.output} ({len(df)} rows)")
    logger.info("First 10 rows of data:")
    logger.info(f"\n{df.head(10).to_string()}")

if __name__ == '__main__':
    app.run(main)