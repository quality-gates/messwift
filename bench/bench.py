from pathlib import Path
import sys,time,os,re,hashlib,statistics,subprocess,resource
from statistics import median
from collections import defaultdict
def stats(x):return '%.3f[%.3f,%.3f]'%(median(x),min(x),max(x))
