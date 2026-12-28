import sys; sys.path.insert(0,sys.argv[1])
import tools, browser, server
tools.HOST='http://127.0.0.1:'+sys.argv[2]; browser.ALLOW_LOCAL=True
sys.argv=['server.py','--port',sys.argv[3],'--data',sys.argv[4]]; sys.exit(server.main())
